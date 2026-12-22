use tracker_domain::ProjectId;
use tracker_protocol::timestamp::format_with_offset;

use super::{
    ApplicationError, ApplicationFailureCategory, ApplicationFailureSource,
    ArchiveInactiveTasksRequest, CreateTaskRequest, HashMap, InactiveTaskPreview,
    InactiveTaskPreviewDto, InactivityPeriod, Method, MoveCandidate, MutationResultDto,
    RemoteApplication, RemoteError, RemoteFailureKind, RemoteSession, Task, TaskChangeRequest,
    TaskId, TaskListItem, TaskName, TaskOrdering, TaskResourceDto, Timestamp, canonical,
    decode_task_item, map_application_error, protocol_failure, task_result,
};

/// Task protocol operations and confirmed task observations.
#[derive(Default)]
pub(super) struct TasksClient {
    task_observation: Option<Vec<TaskListItem>>,
    task_cache: HashMap<TaskId, TaskListItem>,
}

impl TasksClient {
    pub(super) fn tasks(&self, ordering: TaskOrdering) -> Vec<TaskListItem> {
        let mut items = self.task_items().to_vec();
        ordering.sort_items(&mut items);
        items
    }

    pub(super) fn move_candidates(
        &self,
        source_task_id: TaskId,
        query: &str,
    ) -> Vec<MoveCandidate> {
        tracker_application::move_candidates_for_tasks(self.task_items(), source_task_id, query)
    }

    pub(super) fn search_active_tasks(&self, query: &str) -> Vec<TaskId> {
        tracker_application::search_active_tasks_in(self.task_items(), query)
    }

    pub(super) fn task_item(&self, id: TaskId) -> Option<&TaskListItem> {
        self.task_cache
            .get(&id)
            .or_else(|| self.task_items().iter().find(|item| item.task.id() == id))
    }

    pub(super) fn task(&self, id: TaskId) -> Option<&Task> {
        self.task_item(id).map(|item| &item.task)
    }

    pub(super) async fn fetch_task(
        &mut self,
        session: &mut RemoteSession,
        id: TaskId,
    ) -> Result<(TaskResourceDto, TaskListItem), RemoteError> {
        session.ensure_version().await?;
        let dto: TaskResourceDto = session.read(&format!("v1/tasks/{id}")).await?;
        if dto.task.id != id.to_string() {
            return Err(session.record_error(RemoteError::Protocol("invalid task resource".into())));
        }
        let item =
            decode_task_item(dto.task.clone()).map_err(|error| session.record_error(error))?;
        Ok((dto, item))
    }

    /// Reads one task and preserves application error categories.
    pub(super) async fn read_task_item(
        &mut self,
        session: &mut RemoteSession,
        id: TaskId,
    ) -> Result<TaskListItem, ApplicationError> {
        let (_, item) = self
            .fetch_task(session, id)
            .await
            .map_err(|error| map_application_error(&error, None))?;
        self.adopt_task(item.clone());
        session.confirmed();
        Ok(item)
    }

    pub(super) async fn read_task(
        &mut self,
        session: &mut RemoteSession,
        id: TaskId,
    ) -> Result<TaskResourceDto, RemoteError> {
        let (dto, item) = self.fetch_task(session, id).await?;
        self.adopt_task(item);
        session.confirmed();
        Ok(dto)
    }

    /// Maps the preview's candidates to tasks in the confirmed catalog.
    pub(super) fn preview_tasks(
        &self,
        preview: &InactiveTaskPreview,
    ) -> Result<Vec<Task>, ApplicationError> {
        preview
            .candidate_ids
            .iter()
            .map(|&id| {
                self.task(id)
                    .cloned()
                    .ok_or_else(|| protocol_failure("preview candidate is not in the task list"))
            })
            .collect()
    }

    pub(super) fn adopt_task(&mut self, item: TaskListItem) {
        self.task_cache.insert(item.task.id(), item);
    }

    /// Captures candidate identities for the chosen cutoff and threshold.
    pub(super) async fn preview_inactive_tasks_with_period(
        &mut self,
        session: &mut RemoteSession,
        as_of: Timestamp,
        period: InactivityPeriod,
    ) -> Result<InactiveTaskPreview, ApplicationError> {
        session
            .ensure_version()
            .await
            .map_err(|error| map_application_error(&error, None))?;
        let as_of = canonical(as_of);
        let mut url = session.url("v1/tasks/inactive-preview");
        url.query_pairs_mut()
            .append_pair("as_of", &format_with_offset(as_of))
            .append_pair("inactive_days", &period.days().to_string());
        let preview: InactiveTaskPreviewDto = session
            .get(url)
            .await
            .map_err(|error| map_application_error(&error, None))?;
        let preview = InactiveTaskPreview::validated(preview)
            .inspect_err(|_| session.set_failure(RemoteFailureKind::Protocol))?;
        if preview.as_of() != as_of || preview.inactive_days() != period.days() {
            session.set_failure(RemoteFailureKind::Protocol);
            return Err(protocol_failure("invalid inactive task preview"));
        }
        session.confirmed();
        Ok(preview)
    }

    pub(super) fn task_observation(&self) -> Option<&[TaskListItem]> {
        self.task_observation.as_deref()
    }

    pub(super) fn task_items(&self) -> &[TaskListItem] {
        self.task_observation().unwrap_or(&[])
    }

    pub(super) fn adopt_catalog(&mut self, items: Vec<TaskListItem>) {
        self.task_cache.clear();
        self.task_observation = Some(items);
    }

    pub(super) async fn create_task(
        &mut self,
        session: &mut RemoteSession,
        id: TaskId,
        body: &CreateTaskRequest,
    ) -> Result<Task, ApplicationError> {
        session
            .mutation(
                Method::POST,
                "v1/tasks",
                body,
                &body.guard,
                None,
                |result| {
                    let task = task_result(result, id)?;
                    if task.name().as_str() != body.name
                        || task.project_id().map(|id| id.to_string()) != body.project_id
                        || task.is_archived()
                        || task.created_at() != body.occurred_at
                        || task.updated_at() != body.occurred_at
                    {
                        return Err(protocol_failure("created task contradicts command"));
                    }
                    Ok(task)
                },
            )
            .await
    }

    pub(super) async fn task_mutation(
        &mut self,
        session: &mut RemoteSession,
        id: TaskId,
        body: &TaskChangeRequest,
    ) -> Result<Task, ApplicationError> {
        session
            .mutation(
                Method::PATCH,
                &format!("v1/tasks/{id}"),
                body,
                body.guard(),
                None,
                |result| {
                    let task = task_result(result, id)?;
                    let valid = match body {
                        TaskChangeRequest::Rename { name, .. } => task.name().as_str() == name,
                        TaskChangeRequest::Archive { .. } => task.is_archived(),
                        TaskChangeRequest::Restore { .. } => !task.is_archived(),
                        TaskChangeRequest::MoveToProject { project_id, .. } => {
                            task.project_id().map(|id| id.to_string()) == *project_id
                        }
                    };
                    if !valid {
                        return Err(protocol_failure("task result contradicts command"));
                    }
                    Ok(task)
                },
            )
            .await
    }

    /// Archives the tasks that match the preview's period when the command runs.
    pub(super) async fn archive_inactive_tasks(
        &mut self,
        session: &mut RemoteSession,
        body: &ArchiveInactiveTasksRequest,
    ) -> Result<usize, ApplicationError> {
        session
            .mutation(
                Method::POST,
                "v1/tasks/archive-inactive",
                body,
                &body.guard,
                None,
                |result| match result {
                    MutationResultDto::ArchivedInactive { count } => Ok(count),
                    _ => Err(protocol_failure("invalid inactive task archive result")),
                },
            )
            .await
    }
}

impl RemoteApplication {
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
}

fn creation_needs_recovery(error: &ApplicationError, receipt_confirmed: bool) -> bool {
    receipt_confirmed
        || matches!(
            error.failure().source(),
            ApplicationFailureSource::RemoteUnavailable | ApplicationFailureSource::RemoteProtocol
        )
}
