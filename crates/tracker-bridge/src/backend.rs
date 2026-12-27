use jiff::Timestamp;
use jiff::tz::TimeZone;
use tokio::runtime::{Builder, Runtime};
#[cfg(test)]
use tracker_application::TaskOrdering;
use tracker_application::day_overview::OverviewDay;
use tracker_application::{
    ApplicationError, ApplicationFailureCategory, ApplicationFailureSource, ClearActiveTaskOutcome,
    MoveCandidate, SetActiveTaskOutcome, TaskListItem, TrackerApplication, WorklogCursor,
    WorklogPage,
};
use tracker_client::{ClientReport, RefreshError, TrackerBackend};
use tracker_domain::{
    DailyNote, DailyNoteText, InactivityPeriod, NoteDate, Project, ProjectId, ProjectName, Task,
    TaskId, TaskName, TrackingState, Worklog, WorklogId, WorklogSplitMove, WorklogTimes,
};
use tracker_remote::{RemoteApplication, RemoteError};
use tracker_storage::SqliteRepository;

pub(crate) use tracker_client::InactivePreview;

pub(crate) struct Backend {
    application: TrackerBackend,
    runtime: Runtime,
}

#[derive(Debug)]
pub(crate) struct BridgeError {
    /// What the user reads.
    pub message: String,
    pub kind: &'static str,
    pub uncertain: bool,
    /// The technical reason of a failed request to the server, with its URL. Clients log it and never show it.
    pub detail: Option<String>,
}

impl BridgeError {
    /// Describes a failed operation, which may have used the server.
    pub(crate) fn new(error: &ApplicationError, kind: &'static str, uncertain: bool) -> Self {
        Self {
            message: user_message(error),
            kind,
            uncertain,
            detail: matches!(
                error.failure().source(),
                ApplicationFailureSource::RemoteUnavailable
                    | ApplicationFailureSource::RemoteProtocol
            )
            .then(|| log_text(&error.to_string())),
        }
    }
}

/// Keeps a log entry on one line and short, because it can quote the server's answer.
fn log_text(text: &str) -> String {
    text.chars()
        .map(|character| {
            if character.is_control() {
                ' '
            } else {
                character
            }
        })
        .take(1000)
        .collect()
}

/// Says in plain words what went wrong and, for a server problem, what the user can check.
fn user_message(error: &ApplicationError) -> String {
    match error {
        ApplicationError::RemoteUnavailable(_) => {
            "The tracker server is unavailable. Check that it's running without errors and that \
             this computer can reach it."
                .to_owned()
        }
        ApplicationError::RemoteProtocol(_) => {
            "The tracker server sent an answer that this app can't read. Check that the server and \
             the app have the same version."
                .to_owned()
        }
        ApplicationError::Recovery { primary, recovery } => {
            let message = user_message(primary);
            if matches!(
                **primary,
                ApplicationError::RemoteUnavailable(_) | ApplicationError::RemoteProtocol(_)
            ) {
                // The reload failed too, most likely for the same reason.
                return message;
            }
            format!(
                "{}. The data could not be reloaded. {}",
                message.trim_end_matches('.'),
                user_message(recovery)
            )
        }
        _ => error.failure().message().to_owned(),
    }
}

impl From<String> for BridgeError {
    fn from(message: String) -> Self {
        Self {
            message,
            kind: "general",
            uncertain: false,
            detail: None,
        }
    }
}

impl Backend {
    fn new(application: TrackerBackend) -> Result<Self, String> {
        let runtime = Builder::new_current_thread()
            .enable_all()
            .build()
            .map_err(|error| error.to_string())?;
        Ok(Self {
            application,
            runtime,
        })
    }

    pub fn local(application: TrackerApplication<SqliteRepository>) -> Result<Self, String> {
        Self::new(TrackerBackend::Local(application))
    }

    pub fn remote(endpoint: &str) -> Result<Self, String> {
        let application =
            RemoteApplication::disconnected(endpoint).map_err(|error| error.to_string())?;
        Self::new(TrackerBackend::Remote(Box::new(application)))
    }

    pub fn check_connection(&mut self) -> Result<(), BridgeError> {
        self.runtime
            .block_on(self.application.check_connection())
            .map_err(remote_read_error)
    }

    pub fn task_observation(&self) -> Option<Vec<TaskListItem>> {
        self.application.task_observation()
    }
    pub fn tracking_observation(&self) -> Option<TrackingState> {
        self.application.tracking_observation()
    }

    /// Every project. Empty before the first read of the task list, which
    /// brings the projects along.
    pub fn projects(&self) -> &[Project] {
        self.application.projects()
    }

    /// Refreshes the task catalog and tracking state together.
    pub fn refresh_resources(&mut self) -> Result<(), BridgeError> {
        self.runtime
            .block_on(self.application.refresh_task_list())
            .map_err(refresh_error)
    }

    /// Refreshes the task list with totals and returns the report's canonical cutoff.
    pub fn refresh_totals(
        &mut self,
        start: Timestamp,
        end: Timestamp,
        now: Timestamp,
    ) -> Result<super::ReportJson, BridgeError> {
        let report = self
            .runtime
            .block_on(
                self.application
                    .refresh_task_list_with_totals(start, end, now),
            )
            .map_err(refresh_error)?;
        Ok(super::ReportJson {
            rows: report_rows(&report)?,
            now: super::timestamp(report.now),
        })
    }

    #[cfg(test)]
    pub fn tasks(&self, ordering: TaskOrdering) -> Vec<TaskListItem> {
        self.application.tasks(ordering)
    }
    #[cfg(test)]
    pub fn current_tracking(&self) -> &TrackingState {
        self.application.current_tracking()
    }
    pub fn move_candidates(&self, source: TaskId, query: &str) -> Vec<MoveCandidate> {
        self.application.move_candidates(source, query)
    }
    pub fn search_active_tasks(&self, query: &str) -> Vec<TaskId> {
        self.application.search_active_tasks(query)
    }

    fn operation_error(&self, error: ApplicationError, write: bool) -> BridgeError {
        if !self.application.is_remote() {
            return local_error(error);
        }
        let kind = operation_error_kind(&error);
        let uncertain = write
            && self
                .application
                .remote_application()
                .is_some_and(|application| application.last_write_attempted())
            && matches!(kind, "unavailable" | "protocol");
        BridgeError::new(&error, kind, uncertain)
    }

    /// Maps a failed worklog write, keeping the operation's own kind
    /// when `kind` recognizes the failure.
    fn worklog_write_error(
        &self,
        error: ApplicationError,
        kind: fn(&ApplicationError) -> Option<&'static str>,
    ) -> BridgeError {
        let kind = kind(&error);
        let mut mapped = self.operation_error(error, true);
        if let Some(kind) = kind {
            mapped.kind = kind;
        }
        mapped
    }

    /// Maps a failed write that carried reviewed values. A stale value stays a
    /// conflict even when the reload after it fails.
    fn reviewed_write_error(&self, error: ApplicationError) -> BridgeError {
        let kind = task_operation_error_kind(&error);
        let mut mapped = self.operation_error(error, true);
        if kind == "conflict" {
            mapped.kind = kind;
            mapped.uncertain = false;
        }
        mapped
    }

    pub fn create_task(
        &mut self,
        name: TaskName,
        occurred_at: Timestamp,
    ) -> Result<Task, BridgeError> {
        let result = self
            .runtime
            .block_on(self.application.create_task(name, occurred_at));
        result.map_err(|error| self.operation_error(error, true))
    }

    pub fn rename_task_with_expected_name(
        &mut self,
        task_id: TaskId,
        expected_name: TaskName,
        name: TaskName,
        occurred_at: Timestamp,
    ) -> Result<Task, BridgeError> {
        let result = self
            .runtime
            .block_on(self.application.rename_task_with_expected_name(
                task_id,
                &expected_name,
                name,
                occurred_at,
            ));
        result.map_err(|error| self.reviewed_write_error(error))
    }

    pub fn create_task_in_project(
        &mut self,
        name: TaskName,
        project_id: Option<ProjectId>,
        occurred_at: Timestamp,
    ) -> Result<Task, BridgeError> {
        let result = self
            .runtime
            .block_on(
                self.application
                    .create_task_in_project(name, project_id, occurred_at),
            );
        result.map_err(|error| self.operation_error(error, true))
    }

    pub fn move_task_to_project(
        &mut self,
        task_id: TaskId,
        expected_project_id: Option<ProjectId>,
        project_id: Option<ProjectId>,
        occurred_at: Timestamp,
    ) -> Result<Task, BridgeError> {
        let result = self.runtime.block_on(self.application.move_task_to_project(
            task_id,
            expected_project_id,
            project_id,
            occurred_at,
        ));
        result.map_err(|error| self.reviewed_write_error(error))
    }

    pub fn create_project(
        &mut self,
        name: ProjectName,
        occurred_at: Timestamp,
    ) -> Result<Project, BridgeError> {
        let result = self
            .runtime
            .block_on(self.application.create_project(name, occurred_at));
        result.map_err(|error| self.operation_error(error, true))
    }

    pub fn rename_project_with_expected_name(
        &mut self,
        project_id: ProjectId,
        expected_name: ProjectName,
        name: ProjectName,
        occurred_at: Timestamp,
    ) -> Result<Project, BridgeError> {
        let result = self.runtime.block_on(self.application.rename_project(
            project_id,
            &expected_name,
            name,
            occurred_at,
        ));
        result.map_err(|error| self.reviewed_write_error(error))
    }

    /// Test fixtures start or switch tracking without a reviewed active worklog.
    #[cfg(test)]
    pub fn set_active_task(
        &mut self,
        task_id: TaskId,
        occurred_at: Timestamp,
    ) -> Result<SetActiveTaskOutcome, BridgeError> {
        let result = self
            .runtime
            .block_on(self.application.set_active_task(task_id, occurred_at));
        result.map_err(|error| self.operation_error(error, true))
    }

    pub fn clear_active_task(
        &mut self,
        worklog_id: WorklogId,
        occurred_at: Timestamp,
    ) -> Result<ClearActiveTaskOutcome, BridgeError> {
        let result = self
            .runtime
            .block_on(self.application.clear_active_task(worklog_id, occurred_at));
        result.map_err(|error| self.operation_error(error, true))
    }

    pub fn preview_inactive_tasks(
        &mut self,
        as_of: Timestamp,
        period: InactivityPeriod,
    ) -> Result<InactivePreview, BridgeError> {
        let result = self
            .runtime
            .block_on(self.application.preview_inactive_tasks(as_of, period));
        result.map_err(|error| {
            if self.application.is_remote() {
                self.operation_error(error, false)
            } else {
                local_archive_error(error)
            }
        })
    }

    pub fn archive_inactive_tasks(
        &mut self,
        preview: InactivePreview,
    ) -> Result<usize, BridgeError> {
        let result = self
            .runtime
            .block_on(self.application.archive_inactive_tasks(preview));
        result.map_err(|error| {
            if self.application.is_remote() {
                self.operation_error(error, true)
            } else {
                local_archive_error(error)
            }
        })
    }

    pub fn correct_worklog(
        &mut self,
        id: WorklogId,
        expected: WorklogTimes,
        replacement: WorklogTimes,
        occurred_at: Timestamp,
    ) -> Result<Worklog, BridgeError> {
        let result = self.runtime.block_on(self.application.correct_worklog(
            id,
            expected,
            replacement,
            occurred_at,
        ));
        result.map_err(|error| {
            if !self.application.is_remote() {
                return correction_error(error);
            }
            self.worklog_write_error(error, correction_error_kind)
        })
    }

    pub fn move_worklog(
        &mut self,
        id: WorklogId,
        expected_source_task_id: TaskId,
        expected: WorklogTimes,
        destination_task_id: TaskId,
    ) -> Result<Worklog, BridgeError> {
        let result = self.runtime.block_on(self.application.move_worklog(
            id,
            expected_source_task_id,
            expected,
            destination_task_id,
        ));
        result.map_err(|error| self.move_error(error, destination_task_id))
    }

    /// Splits the reviewed worklog; the later half gets a new identifier.
    pub fn split_worklog(
        &mut self,
        reviewed: &Worklog,
        at: Timestamp,
        movement: Option<WorklogSplitMove>,
        occurred_at: Timestamp,
    ) -> Result<(Worklog, Worklog), BridgeError> {
        let result = self.runtime.block_on(self.application.split_worklog(
            reviewed,
            at,
            WorklogId::generate(),
            movement,
            occurred_at,
        ));
        // A split reports failures with the move error kinds on purpose, so both apps handle
        // split and move failures the same way.
        result.map_err(|error| match movement {
            // The remote client rejects an invalid split before sending it,
            // so the cached state is still current.
            _ if matches!(error, ApplicationError::InvalidWorklogSplit(_)) => {
                error.failure().message().to_owned().into()
            }
            Some(movement) => self.move_error(error, movement.destination_task_id),
            None => self.worklog_write_error(error, move_error_kind),
        })
    }

    pub fn delete_completed_worklog(
        &mut self,
        id: WorklogId,
        expected_task_id: TaskId,
        expected: WorklogTimes,
    ) -> Result<Worklog, BridgeError> {
        let result = self
            .runtime
            .block_on(
                self.application
                    .delete_completed_worklog(id, expected_task_id, expected),
            );
        result.map_err(|error| {
            if !self.application.is_remote() {
                return deletion_error(error);
            }
            self.worklog_write_error(error, deletion_error_kind)
        })
    }

    fn move_error(&self, error: ApplicationError, destination: TaskId) -> BridgeError {
        if !self.application.is_remote() {
            return local_move_error(&self.application, error, destination);
        }
        let recovery_failed = error.failure().recovery_failed();
        let kind = if error.failure().source() == ApplicationFailureSource::Operation {
            move_error_kind(&error)
        } else {
            None
        };
        let mut mapped = self.operation_error(error, true);
        if !recovery_failed
            && matches!(mapped.kind, "general" | "worklog_not_found" | "conflict")
            && matches!(
                kind,
                None | Some("worklog_not_found") | Some("destination_unavailable")
            )
            && !mapped.uncertain
            && self
                .application
                .task(destination)
                .is_none_or(|task| task.is_archived())
        {
            mapped.kind = "destination_unavailable";
        } else if let Some(kind) = kind {
            mapped.kind = kind;
        }
        mapped
    }

    pub fn resume_tracking(
        &mut self,
        task_id: TaskId,
        occurred_at: Timestamp,
    ) -> Result<SetActiveTaskOutcome, BridgeError> {
        let result = self.runtime.block_on(
            self.application
                .start_tracking_if_idle(task_id, occurred_at),
        );
        result.map_err(|error| self.operation_error(error, true))
    }

    /// Rejects a tracking command when the reviewed active worklog no longer matches.
    pub fn set_active_task_if_active(
        &mut self,
        task_id: TaskId,
        expected: Option<WorklogId>,
        occurred_at: Timestamp,
    ) -> Result<SetActiveTaskOutcome, BridgeError> {
        let result = self
            .runtime
            .block_on(self.application.set_active_task_with_expected_active(
                task_id,
                expected,
                occurred_at,
            ));
        result.map_err(|error| {
            if !self.application.is_remote()
                && matches!(error, ApplicationError::TrackingStateChanged)
            {
                BridgeError {
                    message: "Tracking state changed. Refresh and retry.".into(),
                    kind: "conflict",
                    uncertain: false,
                    detail: None,
                }
            } else {
                self.operation_error(error, true)
            }
        })
    }

    /// Every note stored for the day. Notes have no cached state, so a
    /// failed read leaves the other resources as they are.
    pub fn daily_notes(&mut self, date: NoteDate) -> Result<Vec<DailyNote>, BridgeError> {
        let result = self.runtime.block_on(self.application.daily_notes(date));
        result.map_err(|error| self.daily_note_error(error, false))
    }

    /// Stores, replaces or deletes the task's note for the day while the
    /// stored text still equals `expected`.
    pub fn save_daily_note(
        &mut self,
        task_id: TaskId,
        date: NoteDate,
        expected: Option<&DailyNoteText>,
        text: Option<&DailyNoteText>,
        occurred_at: Timestamp,
    ) -> Result<Option<DailyNote>, BridgeError> {
        let result = self.runtime.block_on(self.application.save_daily_note(
            task_id,
            date,
            expected,
            text,
            occurred_at,
        ));
        result.map_err(|error| self.daily_note_error(error, true))
    }

    /// Maps a daily note failure. A changed note asks the client to reload
    /// the notes, and a remote write that may have reached the server is
    /// uncertain.
    fn daily_note_error(&self, error: ApplicationError, write: bool) -> BridgeError {
        let failure = error.failure();
        let kind = match (failure.source(), failure.category()) {
            (_, ApplicationFailureCategory::DailyNoteChanged) => "note_changed",
            (ApplicationFailureSource::RemoteUnavailable, _) => "unavailable",
            (ApplicationFailureSource::RemoteProtocol, _) => "protocol",
            _ => "general",
        };
        let remote_failure = matches!(kind, "unavailable" | "protocol");
        let uncertain = write
            && remote_failure
            && self
                .application
                .remote_application()
                .is_some_and(|application| application.last_write_attempted());
        BridgeError::new(&error, kind, uncertain)
    }

    pub fn worklogs_for_task(
        &mut self,
        task_id: TaskId,
        cursor: Option<&WorklogCursor>,
    ) -> Result<WorklogPage, ApplicationError> {
        self.runtime
            .block_on(self.application.worklogs_for_task(task_id, cursor))
    }

    /// The day overview's seven local days of `timezone`, oldest first.
    pub fn day_overview(
        &mut self,
        timezone: &TimeZone,
        now: Timestamp,
    ) -> Result<Vec<OverviewDay>, ApplicationError> {
        self.runtime
            .block_on(self.application.day_overview(timezone, now))
    }

    pub fn history_error(&self, error: ApplicationError) -> BridgeError {
        self.operation_error(error, false)
    }

    pub fn archive_task_with_expected_name(
        &mut self,
        id: TaskId,
        expected_name: TaskName,
        at: Timestamp,
    ) -> Result<Task, BridgeError> {
        let result = self
            .runtime
            .block_on(
                self.application
                    .archive_task_with_expected_name(id, &expected_name, at),
            );
        result.map_err(|error| self.archive_operation_error(error))
    }

    pub fn unarchive_task(&mut self, id: TaskId, at: Timestamp) -> Result<Task, BridgeError> {
        let result = self
            .runtime
            .block_on(self.application.unarchive_task(id, at));
        result.map_err(|error| self.archive_operation_error(error))
    }

    fn archive_operation_error(&self, error: ApplicationError) -> BridgeError {
        if !self.application.is_remote() {
            return local_archive_error(error);
        }
        let mut mapped = archive_error(&error);
        mapped.uncertain &= self
            .application
            .remote_application()
            .is_some_and(|application| application.last_write_attempted());
        mapped
    }
}

fn report_rows(report: &ClientReport) -> Result<Vec<super::ReportRowJson>, BridgeError> {
    report
        .rows
        .iter()
        .map(|row| {
            Ok(super::ReportRowJson {
                task_id: row.task_id.to_string(),
                duration_microseconds: i64::try_from(row.duration.as_micros()).map_err(|_| {
                    BridgeError::from("Report duration exceeds the supported range".to_owned())
                })?,
            })
        })
        .collect()
}

fn remote_read_error(error: RemoteError) -> BridgeError {
    let kind = remote_error_kind(&error);
    // The server answers so when the request names another host than the address it listens on.
    let refused = matches!(&error, RemoteError::Http { status, .. } if status.as_u16() == 403);
    let mut mapped = BridgeError::new(
        &RefreshError::Remote(error).into_application_error(),
        kind,
        false,
    );
    if refused {
        mapped.message = "The tracker server refused this address. Use the IP address and port \
                          that the server listens on."
            .to_owned();
    }
    mapped
}
fn refresh_error(error: RefreshError) -> BridgeError {
    match error {
        RefreshError::Local(error) => local_error(error),
        RefreshError::Remote(error) => remote_read_error(error),
    }
}

fn task_operation_error_kind(error: &ApplicationError) -> &'static str {
    if let ApplicationError::Recovery { primary, .. } = error
        && task_operation_error_kind(primary) == "conflict"
    {
        return "conflict";
    }
    operation_error_kind(error)
}

fn operation_error_kind(error: &ApplicationError) -> &'static str {
    let failure = error.failure();
    match failure.source() {
        ApplicationFailureSource::RemoteUnavailable => "unavailable",
        ApplicationFailureSource::RemoteProtocol => "protocol",
        ApplicationFailureSource::Operation
            if failure.category() != ApplicationFailureCategory::General
                || failure.message().contains("changed") =>
        {
            "conflict"
        }
        _ => "general",
    }
}

fn local_error(error: ApplicationError) -> BridgeError {
    let mut mapped: BridgeError = error.failure().message().to_owned().into();
    if error.failure().category() == ApplicationFailureCategory::TaskChanged {
        mapped.kind = "conflict";
    }
    mapped
}

fn local_move_error(
    application: &TrackerBackend,
    error: ApplicationError,
    destination_task_id: TaskId,
) -> BridgeError {
    let recovery_failed = error.failure().recovery_failed();
    let mut mapped = move_error(error);
    if mapped.kind == "general"
        && !recovery_failed
        && application
            .task(destination_task_id)
            .is_none_or(|task| task.is_archived())
    {
        mapped.kind = "destination_unavailable";
    }
    mapped
}

fn local_archive_error(error: ApplicationError) -> BridgeError {
    let committed = matches!(error, ApplicationError::TaskRecovery(_));
    let mut mapped = archive_error(&error);
    mapped.uncertain = committed;
    mapped
}

fn archive_error(error: &ApplicationError) -> BridgeError {
    let failure = error.failure();
    // TaskChanged needs no arm: task_operation_error_kind already reports it as a conflict.
    let kind = match failure.category() {
        ApplicationFailureCategory::ActiveTask => "task_active",
        ApplicationFailureCategory::TaskNotFound => "task_not_found",
        _ => task_operation_error_kind(error),
    };
    let uncertain = kind != "conflict"
        && matches!(
            failure.source(),
            ApplicationFailureSource::RemoteUnavailable | ApplicationFailureSource::RemoteProtocol
        );
    BridgeError::new(error, kind, uncertain)
}

fn correction_error_kind(error: &ApplicationError) -> Option<&'static str> {
    match error.failure().category() {
        ApplicationFailureCategory::WorklogChanged => Some("worklog_changed"),
        ApplicationFailureCategory::WorklogOverlap => Some("worklog_overlap"),
        _ => None,
    }
}

fn correction_error(error: ApplicationError) -> BridgeError {
    let kind = correction_error_kind(&error).unwrap_or("general");
    BridgeError::new(&error, kind, false)
}

fn deletion_error_kind(error: &ApplicationError) -> Option<&'static str> {
    match error.failure().category() {
        ApplicationFailureCategory::WorklogNotFound => Some("worklog_not_found"),
        ApplicationFailureCategory::WorklogChanged => Some("worklog_changed"),
        ApplicationFailureCategory::ActiveWorklog => Some("worklog_active"),
        _ => None,
    }
}

fn deletion_error(error: ApplicationError) -> BridgeError {
    let kind = deletion_error_kind(&error).unwrap_or("general");
    BridgeError::new(&error, kind, false)
}

fn move_error_kind(error: &ApplicationError) -> Option<&'static str> {
    match error.failure().category() {
        ApplicationFailureCategory::WorklogNotFound => Some("worklog_not_found"),
        ApplicationFailureCategory::WorklogChanged => Some("worklog_changed"),
        ApplicationFailureCategory::WorklogOverlap => Some("worklog_overlap"),
        ApplicationFailureCategory::TaskNotFound => Some("destination_unavailable"),
        _ => None,
    }
}

fn move_error(error: ApplicationError) -> BridgeError {
    let kind = move_error_kind(&error).unwrap_or("general");
    BridgeError::new(&error, kind, false)
}

fn remote_error_kind(error: &RemoteError) -> &'static str {
    if error.is_unavailable() {
        "unavailable"
    } else if matches!(error, RemoteError::Http { status, .. } if status.as_u16() == 409) {
        "conflict"
    } else {
        "protocol"
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn recovered_application_errors_keep_general_and_conflict_distinct() {
        for (category, message, expected) in [
            (
                ApplicationFailureCategory::General,
                "Task not found",
                "general",
            ),
            (
                ApplicationFailureCategory::General,
                "Tracker state changed. Refresh and retry.",
                "conflict",
            ),
            (
                ApplicationFailureCategory::WorklogHistoryChanged,
                "Reload worklog history",
                "conflict",
            ),
        ] {
            let error = ApplicationError::semantic_failure(category, message);
            assert_eq!(operation_error_kind(&error), expected);
        }
    }

    #[test]
    fn recovered_remote_failures_keep_their_source() {
        assert_eq!(
            operation_error_kind(&ApplicationError::RemoteUnavailable(
                "remote server error".into()
            )),
            "unavailable"
        );
        assert_eq!(
            operation_error_kind(&ApplicationError::RemoteProtocol("invalid response".into())),
            "protocol"
        );
        assert_eq!(
            operation_error_kind(&ApplicationError::storage_failure("local storage error")),
            "general"
        );
    }
}

#[cfg(test)]
mod move_mapping_tests {
    use super::*;

    #[test]
    fn move_error_kinds_name_the_failed_part_of_the_move() {
        for (category, expected) in [
            (
                ApplicationFailureCategory::WorklogNotFound,
                Some("worklog_not_found"),
            ),
            (
                ApplicationFailureCategory::WorklogChanged,
                Some("worklog_changed"),
            ),
            (
                ApplicationFailureCategory::WorklogOverlap,
                Some("worklog_overlap"),
            ),
            (
                ApplicationFailureCategory::TaskNotFound,
                Some("destination_unavailable"),
            ),
            (ApplicationFailureCategory::General, None),
        ] {
            let error = ApplicationError::semantic_failure(category, "Move failed");
            assert_eq!(move_error_kind(&error), expected, "{category:?}");
        }
    }
}

#[cfg(test)]
mod archive_mapping_tests {
    use super::*;
    use tracker_application::RepositoryError;

    #[test]
    fn the_message_names_the_first_server_problem_and_keeps_the_text_of_other_failures() {
        let unavailable = || ApplicationError::RemoteUnavailable("http://host/v1/tasks".into());
        let unreadable = || ApplicationError::RemoteProtocol("line 1 column 1".into());
        let refused = || {
            ApplicationError::semantic_failure(ApplicationFailureCategory::General, "Name is taken")
        };
        for (error, start) in [
            (unavailable(), "The tracker server is unavailable. Check"),
            (unreadable(), "The tracker server sent an answer that"),
            (
                unavailable().with_recovery_failure(unreadable()),
                "The tracker server is unavailable. Check",
            ),
            (
                unreadable().with_recovery_failure(unavailable()),
                "The tracker server sent an answer that",
            ),
            (
                refused().with_recovery_failure(unavailable()),
                "Name is taken. The data could not be reloaded. The tracker server is unavailable.",
            ),
        ] {
            let mapped = BridgeError::new(&error, "general", false);
            assert!(mapped.message.starts_with(start), "{mapped:?}");
            assert!(
                !mapped.message.contains("State recovery failed: The"),
                "{mapped:?}"
            );
            assert!(!mapped.message.contains("http://"), "{mapped:?}");
            assert_eq!(mapped.detail, Some(error.to_string()));
        }
        assert_eq!(BridgeError::new(&refused(), "general", false).detail, None);
    }

    #[test]
    fn a_forbidden_request_asks_for_the_servers_ip_address() {
        let status = |code: u16| {
            remote_read_error(RemoteError::Http {
                status: code.try_into().unwrap(),
                body: Vec::new(),
            })
        };
        assert!(status(403).message.contains("Use the IP address"));
        assert!(!status(404).message.contains("Use the IP address"));
        assert!(status(403).detail.unwrap().contains("HTTP 403"));
    }

    #[test]
    fn the_log_text_stays_on_one_short_line() {
        let error = ApplicationError::RemoteProtocol(format!("a\nb\u{1b}[31m{}", "x".repeat(2000)));
        let detail = BridgeError::new(&error, "protocol", false).detail.unwrap();
        assert!(detail.contains("a b [31mx"), "{detail}");
        assert!(!detail.contains(char::is_control));
        assert_eq!(detail.len(), 1000);
    }

    #[test]
    fn task_error_mapping_preserves_primary_categories_and_failed_recovery() {
        for (category, kind) in [
            (ApplicationFailureCategory::ActiveTask, "task_active"),
            (ApplicationFailureCategory::TaskNotFound, "task_not_found"),
        ] {
            let error =
                tracker_application::ApplicationError::semantic_failure(category, "Failure")
                    .with_recovery_failure(
                        tracker_application::ApplicationError::RemoteUnavailable("offline".into()),
                    );
            let mapped = archive_error(&error);
            assert_eq!(mapped.kind, kind);
            assert!(mapped.uncertain);
        }
        let storage = ApplicationError::TaskRecovery(RepositoryError::Backend {
            message: "read failed".into(),
        });
        let mapped = local_archive_error(storage);
        assert_eq!(mapped.kind, "general");
        assert!(mapped.uncertain);
        let write_failure =
            local_archive_error(ApplicationError::Repository(RepositoryError::Backend {
                message: "write failed".into(),
            }));
        assert_eq!(write_failure.kind, "general");
        assert!(!write_failure.uncertain);
        for (error, kind) in [
            (
                ApplicationError::RemoteUnavailable("offline".into()),
                "unavailable",
            ),
            (
                ApplicationError::RemoteProtocol("malformed".into()),
                "protocol",
            ),
        ] {
            let mapped = archive_error(&error);
            assert_eq!(mapped.kind, kind);
            assert!(mapped.uncertain);
        }
    }
}
