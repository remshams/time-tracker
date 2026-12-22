use tracker_application::TaskWorklog;
use tracker_application::timestamps::canonical_worklog;
use tracker_domain::{DailyNote, DailyNoteText, NoteDate, Project, ProjectId, ProjectName};
use tracker_protocol::timestamp::format_with_offset;
use tracker_protocol::{
    CreateProjectRequest, DailyNotesDto, ProjectChangeRequest, SaveDailyNoteRequest,
    WorklogRangeDto,
};

use super::daily_notes::{daily_note_result, decode_daily_notes};
use super::decoding::TaskListState;
use super::error::map_write_error;
use super::projects::ProjectsClient;
use super::worklog_range::decode_worklog_range;
use super::{
    ApplicationError, ApplicationFailureCategory, ArchiveInactiveTasksRequest,
    ClearActiveTaskOutcome, CreateTaskRequest, DeleteWorklogRequest, GlobalWorklogCursor,
    GlobalWorklogPage, InactiveTaskPreview, InactivityPeriod, MoveCandidate, RemoteError,
    RemoteFailureKind, RemoteSession, ReportDto, ReportsClient, SetActiveTaskOutcome,
    SetTrackingRequest, SplitWorklogRequest, Task, TaskChangeRequest, TaskId, TaskListItem,
    TaskListStateDto, TaskName, TaskOrdering, TaskResourceDto, TasksClient, Timestamp,
    TrackingClient, TrackingState, Worklog, WorklogChangeRequest, WorklogCursor, WorklogId,
    WorklogPage, WorklogSplitMove, WorklogSplitMoveDto, WorklogTimes, WorklogsClient, WriteGuard,
    active_id, canonical, creation_needs_recovery, decode_task_list_state, map_application_error,
    protocol_failure,
};

/// Coordinates remote tracker workflows across resource clients.
pub struct RemoteApplication {
    session: RemoteSession,
    tasks: TasksClient,
    tracking: TrackingClient,
    worklogs: WorklogsClient,
    reports: ReportsClient,
    projects: ProjectsClient,
    pending_create: Option<CreateTaskRequest>,
}

impl RemoteApplication {
    pub fn disconnected(endpoint: &str) -> Result<Self, RemoteError> {
        Ok(Self {
            session: RemoteSession::new(endpoint)?,
            tasks: TasksClient::default(),
            tracking: TrackingClient::default(),
            worklogs: WorklogsClient,
            reports: ReportsClient::default(),
            projects: ProjectsClient::default(),
            pending_create: None,
        })
    }

    /// Checks compatibility without loading tasks or tracking.
    pub async fn connect(endpoint: &str) -> Result<Self, RemoteError> {
        let mut client = Self::disconnected(endpoint)?;
        client.check_connection().await?;
        Ok(client)
    }

    pub async fn check_connection(&mut self) -> Result<(), RemoteError> {
        self.session.check_connection().await
    }

    /// Adopts the task catalog, tracking and projects from one coherent
    /// server read.
    pub async fn refresh_task_list(&mut self) -> Result<(), RemoteError> {
        self.session.ensure_version().await?;
        let dto: TaskListStateDto = self.session.read("v1/tasks").await?;
        let state =
            decode_task_list_state(dto).map_err(|error| self.session.record_error(error))?;
        self.adopt_task_list(state);
        self.session.confirmed();
        Ok(())
    }

    fn adopt_task_list(&mut self, state: TaskListState) {
        self.tasks.adopt_catalog(state.items);
        self.tracking.adopt(state.tracking);
        self.projects.adopt(state.projects);
    }

    /// Every project, archived ones included, ordered by ID, from the last
    /// read that returned the task list or a worklog range.
    pub fn projects(&self) -> &[Project] {
        self.projects.projects()
    }

    /// Validates a daily overview before publishing its task list, tracking and totals together.
    pub async fn refresh_task_list_with_totals(
        &mut self,
        start: Timestamp,
        end: Timestamp,
        now: Timestamp,
    ) -> Result<(), RemoteError> {
        let dto = self
            .reports
            .fetch_daily_overview(&mut self.session, start, end, now)
            .await?;
        let state = decode_task_list_state(TaskListStateDto {
            tasks: dto.tasks,
            active_worklog: dto.active_worklog,
            projects: dto.projects,
        })
        .map_err(|error| self.session.record_error(error))?;
        self.adopt_task_list(state);
        self.reports.adopt(dto.totals);
        self.session.confirmed();
        Ok(())
    }

    pub fn last_write_attempted(&self) -> bool {
        self.session.last_write_attempted()
    }

    pub fn last_failure(&self) -> Option<RemoteFailureKind> {
        self.session.last_failure()
    }

    fn guard() -> WriteGuard {
        WriteGuard {
            request_id: uuid::Uuid::now_v7().to_string(),
        }
    }

    async fn finish_mutation<T>(
        &mut self,
        result: Result<T, ApplicationError>,
    ) -> Result<T, ApplicationError> {
        if !self.session.last_write_attempted() {
            return result;
        }
        let recovered = self.refresh_task_list().await;
        match (result, recovered) {
            (Ok(value), Ok(())) => {
                self.session.confirmed();
                Ok(value)
            }
            // A validated receipt confirms the write even if resource recovery fails.
            (Ok(value), Err(_)) => Ok(value),
            (Err(error), Ok(())) => Err(error),
            (Err(error), Err(recovery_error)) => {
                Err(error.with_recovery_failure(map_application_error(&recovery_error, None)))
            }
        }
    }

    pub fn tasks(&self, ordering: TaskOrdering) -> Vec<TaskListItem> {
        self.tasks.tasks(ordering)
    }

    pub fn move_candidates(&self, source_task_id: TaskId, query: &str) -> Vec<MoveCandidate> {
        self.tasks.move_candidates(source_task_id, query)
    }

    pub fn search_active_tasks(&self, query: &str) -> Vec<TaskId> {
        self.tasks.search_active_tasks(query)
    }

    pub fn task_item(&self, id: TaskId) -> Option<&TaskListItem> {
        self.tasks.task_item(id)
    }

    pub fn task(&self, id: TaskId) -> Option<&Task> {
        self.tasks.task(id)
    }

    /// Reads one task and preserves application error categories.
    pub async fn read_task_item(&mut self, id: TaskId) -> Result<TaskListItem, ApplicationError> {
        self.tasks.read_task_item(&mut self.session, id).await
    }

    pub async fn read_task(&mut self, id: TaskId) -> Result<TaskResourceDto, RemoteError> {
        self.tasks.read_task(&mut self.session, id).await
    }

    /// Reads the task list once and returns the preview's candidates for display.
    pub async fn resolve_preview_tasks(
        &mut self,
        preview: &InactiveTaskPreview,
    ) -> Result<Vec<Task>, ApplicationError> {
        self.refresh_task_list()
            .await
            .map_err(|error| map_application_error(&error, None))?;
        self.tasks
            .preview_tasks(preview)
            .inspect_err(|_| self.session.set_failure(RemoteFailureKind::Protocol))
    }

    /// Captures candidate identities for the chosen cutoff and threshold.
    pub async fn preview_inactive_tasks_with_period(
        &mut self,
        as_of: Timestamp,
        period: InactivityPeriod,
    ) -> Result<InactiveTaskPreview, ApplicationError> {
        self.tasks
            .preview_inactive_tasks_with_period(&mut self.session, as_of, period)
            .await
    }

    /// Returns the confirmed task catalog, or `None` before the first task-list read.
    pub fn task_observation(&self) -> Option<&[TaskListItem]> {
        self.tasks.task_observation()
    }

    pub async fn refresh_tracking(&mut self) -> Result<(), RemoteError> {
        self.tracking.refresh_tracking(&mut self.session).await
    }

    pub fn current_tracking(&self) -> &TrackingState {
        self.tracking.current_tracking()
    }

    /// Returns the confirmed tracking state, or `None` before the first tracking read.
    pub fn tracking_observation(&self) -> Option<&TrackingState> {
        self.tracking.tracking_observation()
    }

    pub async fn worklogs_for_task(
        &mut self,
        task_id: TaskId,
        after: Option<&WorklogCursor>,
    ) -> Result<WorklogPage, ApplicationError> {
        self.worklogs
            .worklogs_for_task(&mut self.session, task_id, after)
            .await
    }

    pub async fn all_worklogs(
        &mut self,
        after: Option<&GlobalWorklogCursor>,
    ) -> Result<GlobalWorklogPage, ApplicationError> {
        self.worklogs.all_worklogs(&mut self.session, after).await
    }

    /// Publishes validated totals only after the echoed microsecond context matches the request.
    pub async fn task_totals(
        &mut self,
        start: Timestamp,
        end: Timestamp,
        now: Timestamp,
    ) -> Result<ReportDto, ApplicationError> {
        self.reports
            .task_totals(&mut self.session, start, end, now)
            .await
    }

    pub fn report_observation(&self) -> Option<&ReportDto> {
        self.reports.report_observation()
    }

    pub async fn create_task(
        &mut self,
        name: TaskName,
        occurred_at: Timestamp,
    ) -> Result<Task, ApplicationError> {
        self.create_task_in_project(name, None, occurred_at).await
    }

    /// Creates a task in `project_id`, or in no project for `None`. The
    /// server refuses a missing or archived project.
    pub async fn create_task_in_project(
        &mut self,
        name: TaskName,
        project_id: Option<ProjectId>,
        occurred_at: Timestamp,
    ) -> Result<Task, ApplicationError> {
        self.session.begin_command();
        let project_id = project_id.map(|id| id.to_string());
        if let Some(task) = self
            .recover_pending_create(&name, project_id.as_deref())
            .await?
        {
            return Ok(task);
        }
        let pending_create = self.pending_create.clone();
        let body = self
            .pending_create
            .clone()
            .unwrap_or_else(|| CreateTaskRequest {
                task_id: TaskId::generate().to_string(),
                name: name.as_str().to_owned(),
                project_id,
                occurred_at: canonical(occurred_at),
                guard: Self::guard(),
            });
        let id = body
            .task_id
            .parse()
            .map_err(|_| protocol_failure("invalid pending task id"))?;
        self.session
            .ensure_version()
            .await
            .map_err(|error| map_application_error(&error, None))?;
        self.pending_create = Some(body.clone());
        let result = self.tasks.create_task(&mut self.session, id, &body).await;
        let receipt_confirmed = result.is_ok();
        let result = self.finish_mutation(result).await;
        if !self.session.last_write_attempted() {
            self.pending_create = pending_create;
        } else if !result
            .as_ref()
            .is_err_and(|error| creation_needs_recovery(error, receipt_confirmed))
        {
            self.pending_create = None;
        }
        result
    }

    /// Settles an earlier creation whose outcome is unknown. If the server
    /// has its task, the creation is done, and the task is returned when it
    /// is the one asked for now. Otherwise only the same creation may be sent
    /// again.
    async fn recover_pending_create(
        &mut self,
        name: &TaskName,
        project_id: Option<&str>,
    ) -> Result<Option<Task>, ApplicationError> {
        let Some(pending) = self.pending_create.clone() else {
            return Ok(None);
        };
        self.refresh_task_list()
            .await
            .map_err(|error| map_application_error(&error, None))?;
        let same = pending.name == name.as_str() && pending.project_id.as_deref() == project_id;
        let id = pending
            .task_id
            .parse()
            .map_err(|_| protocol_failure("invalid pending task id"))?;
        if let Some(task) = self.task(id).cloned() {
            self.pending_create = None;
            return Ok(same.then_some(task));
        }
        if same {
            return Ok(None);
        }
        Err(ApplicationError::semantic_failure(
            ApplicationFailureCategory::General,
            "Recover the pending task creation before creating another task",
        ))
    }

    /// Renames the task whatever its current name on the server.
    pub async fn rename_task(
        &mut self,
        id: TaskId,
        name: TaskName,
        occurred_at: Timestamp,
    ) -> Result<Task, ApplicationError> {
        self.session.begin_command();
        self.task_mutation(id, Self::rename_request(None, name, occurred_at))
            .await
    }

    /// Archives the task whatever its current name on the server.
    pub async fn archive_task(
        &mut self,
        id: TaskId,
        occurred_at: Timestamp,
    ) -> Result<Task, ApplicationError> {
        self.session.begin_command();
        self.task_mutation(id, Self::archive_request(None, occurred_at))
            .await
    }

    fn rename_request(
        expected_name: Option<&TaskName>,
        name: TaskName,
        occurred_at: Timestamp,
    ) -> TaskChangeRequest {
        TaskChangeRequest::Rename {
            expected_name: expected_name.map(|expected| expected.as_str().to_owned()),
            name: name.as_str().to_owned(),
            occurred_at: canonical(occurred_at),
            guard: Self::guard(),
        }
    }

    fn archive_request(
        expected_name: Option<&TaskName>,
        occurred_at: Timestamp,
    ) -> TaskChangeRequest {
        TaskChangeRequest::Archive {
            expected_name: expected_name.map(|expected| expected.as_str().to_owned()),
            occurred_at: canonical(occurred_at),
            guard: Self::guard(),
        }
    }

    pub async fn unarchive_task(
        &mut self,
        id: TaskId,
        occurred_at: Timestamp,
    ) -> Result<Task, ApplicationError> {
        self.session.begin_command();
        self.task_mutation(
            id,
            TaskChangeRequest::Restore {
                occurred_at: canonical(occurred_at),
                guard: Self::guard(),
            },
        )
        .await
    }

    /// Moves the task, and with it all its time, to `project_id`, or out of
    /// its project for `None`. The server refuses the move when the stored
    /// project differs from `expected_project_id`.
    pub async fn move_task_to_project(
        &mut self,
        id: TaskId,
        expected_project_id: Option<ProjectId>,
        project_id: Option<ProjectId>,
        occurred_at: Timestamp,
    ) -> Result<Task, ApplicationError> {
        self.session.begin_command();
        self.task_mutation(
            id,
            TaskChangeRequest::MoveToProject {
                expected_project_id: expected_project_id.map(|id| id.to_string()),
                project_id: project_id.map(|id| id.to_string()),
                occurred_at: canonical(occurred_at),
                guard: Self::guard(),
            },
        )
        .await
    }

    /// Creates a project. The server refuses a name that another project
    /// has, ignoring case. Creating it again after a lost reply also gets
    /// that refusal, and the reload that follows shows the project.
    pub async fn create_project(
        &mut self,
        name: ProjectName,
        occurred_at: Timestamp,
    ) -> Result<Project, ApplicationError> {
        self.session.begin_command();
        let id = ProjectId::generate();
        let body = CreateProjectRequest {
            project_id: id.to_string(),
            name: name.as_str().to_owned(),
            occurred_at: canonical(occurred_at),
            guard: Self::guard(),
        };
        let result = self
            .projects
            .create_project(&mut self.session, id, &body)
            .await;
        self.finish_mutation(result).await
    }

    /// Renames a project while its stored name still equals `expected_name`.
    pub async fn rename_project(
        &mut self,
        id: ProjectId,
        expected_name: &ProjectName,
        name: ProjectName,
        occurred_at: Timestamp,
    ) -> Result<Project, ApplicationError> {
        self.session.begin_command();
        let body = ProjectChangeRequest::Rename {
            expected_name: expected_name.as_str().to_owned(),
            name: name.as_str().to_owned(),
            occurred_at: canonical(occurred_at),
            guard: Self::guard(),
        };
        let result = self
            .projects
            .change_project(&mut self.session, id, &body)
            .await;
        self.finish_mutation(result).await
    }

    async fn task_mutation(
        &mut self,
        id: TaskId,
        body: TaskChangeRequest,
    ) -> Result<Task, ApplicationError> {
        let result = self.tasks.task_mutation(&mut self.session, id, &body).await;
        self.finish_mutation(result).await
    }

    /// Archives the tasks that match the preview's period when the command runs.
    pub async fn archive_inactive_tasks(
        &mut self,
        preview: &InactiveTaskPreview,
    ) -> Result<usize, ApplicationError> {
        self.session.begin_command();
        let preview = &preview.dto;
        let body = ArchiveInactiveTasksRequest {
            as_of: preview.as_of,
            inactive_days: preview.inactive_days,
            guard: Self::guard(),
        };
        let result = self
            .tasks
            .archive_inactive_tasks(&mut self.session, &body)
            .await;
        self.finish_mutation(result).await
    }

    /// Keeps the name the user reviewed even when background reads update the cache.
    pub async fn rename_task_with_expected_name(
        &mut self,
        id: TaskId,
        expected_name: &TaskName,
        name: TaskName,
        occurred_at: Timestamp,
    ) -> Result<Task, ApplicationError> {
        self.session.begin_command();
        self.task_mutation(
            id,
            Self::rename_request(Some(expected_name), name, occurred_at),
        )
        .await
    }

    /// Keeps the name the user reviewed even when background reads update the cache.
    pub async fn archive_task_with_expected_name(
        &mut self,
        id: TaskId,
        expected_name: &TaskName,
        occurred_at: Timestamp,
    ) -> Result<Task, ApplicationError> {
        self.session.begin_command();
        self.task_mutation(id, Self::archive_request(Some(expected_name), occurred_at))
            .await
    }

    /// Reads tracking once so a command without a reviewed timer names the one it replaces.
    async fn establish_tracking_baseline(&mut self) -> Result<(), ApplicationError> {
        self.refresh_task_list()
            .await
            .map_err(|error| map_application_error(&error, None))
    }

    pub async fn set_active_task(
        &mut self,
        task_id: TaskId,
        occurred_at: Timestamp,
    ) -> Result<SetActiveTaskOutcome, ApplicationError> {
        self.session.begin_command();
        if self.tracking_observation().is_none() {
            self.establish_tracking_baseline().await?;
        }
        self.set_active_task_with_expected_active(
            task_id,
            active_id(self.current_tracking()),
            occurred_at,
        )
        .await
    }

    /// Sends the active worklog the caller reviewed; the server rejects the switch if it changed.
    pub async fn set_active_task_with_expected_active(
        &mut self,
        task_id: TaskId,
        expected_active: Option<WorklogId>,
        occurred_at: Timestamp,
    ) -> Result<SetActiveTaskOutcome, ApplicationError> {
        self.session.begin_command();
        let new_id = WorklogId::generate();
        let body = SetTrackingRequest {
            task_id: Some(task_id.to_string()),
            worklog_id: Some(new_id.to_string()),
            expected_active: expected_active.map(|id| id.to_string()),
            occurred_at: canonical(occurred_at),
            guard: Self::guard(),
        };
        let result = self
            .tracking
            .set_active_task(&mut self.session, task_id, new_id, expected_active, &body)
            .await;
        self.finish_mutation(result).await
    }

    pub async fn clear_active_task(
        &mut self,
        expected_active: WorklogId,
        occurred_at: Timestamp,
    ) -> Result<ClearActiveTaskOutcome, ApplicationError> {
        self.session.begin_command();
        let body = SetTrackingRequest {
            task_id: None,
            worklog_id: None,
            expected_active: Some(expected_active.to_string()),
            occurred_at: canonical(occurred_at),
            guard: Self::guard(),
        };
        let result = self
            .tracking
            .clear_active_task(&mut self.session, expected_active, &body)
            .await;
        self.finish_mutation(result).await
    }

    pub async fn move_worklog(
        &mut self,
        id: WorklogId,
        expected_source_task_id: TaskId,
        expected: WorklogTimes,
        destination_task_id: TaskId,
    ) -> Result<Worklog, ApplicationError> {
        self.session.begin_command();
        let body = WorklogChangeRequest::Move {
            expected_task_id: expected_source_task_id.to_string(),
            expected_start: canonical(expected.start()),
            expected_end: expected.end().map(canonical),
            destination_task_id: destination_task_id.to_string(),
            guard: Self::guard(),
        };
        let result = self
            .worklogs
            .move_worklog(&mut self.session, id, expected, destination_task_id, &body)
            .await;
        self.finish_mutation(result).await
    }

    /// Splits the reviewed worklog at `at` and optionally moves one half.
    ///
    /// The halves are validated locally before the request and the receipt
    /// must return exactly those halves.
    pub async fn split_worklog(
        &mut self,
        reviewed: &Worklog,
        at: Timestamp,
        later_id: WorklogId,
        movement: Option<WorklogSplitMove>,
        occurred_at: Timestamp,
    ) -> Result<(Worklog, Worklog), ApplicationError> {
        self.session.begin_command();
        let Some(reviewed) = canonical_worklog(reviewed) else {
            let id = reviewed.id();
            return Err(tracker_application::RepositoryError::WorklogChanged { id }.into());
        };
        let expected =
            reviewed.split_at(canonical(at), later_id, canonical(occurred_at), movement)?;
        let body = SplitWorklogRequest {
            expected_task_id: reviewed.task_id().to_string(),
            expected_start: reviewed.start(),
            expected_end: reviewed.end(),
            split_at: expected.1.start(),
            later_worklog_id: later_id.to_string(),
            movement: movement.map(|movement| WorklogSplitMoveDto {
                half: movement.half.into(),
                destination_task_id: movement.destination_task_id.to_string(),
            }),
            occurred_at: canonical(occurred_at),
            guard: Self::guard(),
        };
        let result = self
            .worklogs
            .split_worklog(&mut self.session, &expected, &body)
            .await;
        self.finish_mutation(result).await
    }

    /// Every note stored for the day, ordered by task ID.
    ///
    /// A server without daily notes answers with a bare 404, which is
    /// reported as a server that needs an update.
    pub async fn daily_notes(
        &mut self,
        date: NoteDate,
    ) -> Result<Vec<DailyNote>, ApplicationError> {
        self.session
            .ensure_version()
            .await
            .map_err(|error| map_application_error(&error, None))?;
        let dto: DailyNotesDto = self
            .session
            .read(&format!("v1/daily-notes/{date}"))
            .await
            // The write mapping also turns a bare 404 into "update the server",
            // which is what a server without daily notes answers.
            .map_err(|error| map_write_error(&error, None))?;
        decode_daily_notes(dto, date)
    }

    /// Every worklog that overlaps `[from, to)`, across all tasks, with its
    /// task. The bounds are canonicalized to microseconds. The read leaves
    /// the cached tasks and tracking as they are and adopts its projects.
    ///
    /// A server without the range read answers with a bare 404, which is
    /// reported as a server that needs an update.
    pub async fn worklogs_in_range(
        &mut self,
        from: Timestamp,
        to: Timestamp,
    ) -> Result<Vec<TaskWorklog>, ApplicationError> {
        let (from, to) = (canonical(from), canonical(to));
        self.session
            .ensure_version()
            .await
            .map_err(|error| map_application_error(&error, None))?;
        let mut url = self.session.url("v1/state/worklog-range");
        url.query_pairs_mut()
            .append_pair("from", &format_with_offset(from))
            .append_pair("to", &format_with_offset(to));
        let dto: WorklogRangeDto = self
            .session
            .get(url)
            .await
            .map_err(|error| map_write_error(&error, None))?;
        let read = decode_worklog_range(dto, from, to)?;
        self.projects.adopt(read.projects);
        self.session.confirmed();
        Ok(read.worklogs)
    }

    /// Stores, replaces or deletes the task's note for the day while the
    /// stored text still equals `expected`. Notes have no cached state, so a
    /// failed save needs no recovery read.
    pub async fn save_daily_note(
        &mut self,
        task_id: TaskId,
        date: NoteDate,
        expected: Option<&DailyNoteText>,
        text: Option<&DailyNoteText>,
        occurred_at: Timestamp,
    ) -> Result<Option<DailyNote>, ApplicationError> {
        self.session.begin_command();
        let body = SaveDailyNoteRequest {
            expected_text: expected.map(|text| text.as_str().to_owned()),
            text: text.map_or_else(String::new, |text| text.as_str().to_owned()),
            occurred_at: canonical(occurred_at),
            guard: Self::guard(),
        };
        self.session
            .mutation(
                reqwest::Method::PUT,
                &format!("v1/daily-notes/{date}/{task_id}"),
                &body,
                &body.guard,
                None,
                |result| daily_note_result(result, task_id, date, text),
            )
            .await
    }

    pub async fn correct_worklog(
        &mut self,
        id: WorklogId,
        expected: WorklogTimes,
        replacement: WorklogTimes,
        occurred_at: Timestamp,
    ) -> Result<Worklog, ApplicationError> {
        self.session.begin_command();
        let body = WorklogChangeRequest::Correct {
            expected_start: canonical(expected.start()),
            expected_end: expected.end().map(canonical),
            replacement_start: canonical(replacement.start()),
            replacement_end: replacement.end().map(canonical),
            occurred_at: canonical(occurred_at),
            guard: Self::guard(),
        };
        let result = self
            .worklogs
            .correct_worklog(&mut self.session, id, replacement, &body)
            .await;
        self.finish_mutation(result).await
    }

    pub async fn delete_completed_worklog(
        &mut self,
        id: WorklogId,
        expected_task_id: TaskId,
        expected: WorklogTimes,
    ) -> Result<Worklog, ApplicationError> {
        self.session.begin_command();
        let end = expected
            .end()
            .ok_or_else(|| ApplicationError::active_worklog(id))?;
        let body = DeleteWorklogRequest {
            expected_task_id: expected_task_id.to_string(),
            expected_start: canonical(expected.start()),
            expected_end: canonical(end),
            guard: Self::guard(),
        };
        let result = self
            .worklogs
            .delete_completed_worklog(&mut self.session, id, expected_task_id, expected, &body)
            .await;
        self.finish_mutation(result).await
    }
}
