use chrono::{DateTime, Utc};
use tokio::runtime::{Builder, Runtime};
#[cfg(test)]
use tracker_application::TaskOrdering;
use tracker_application::{
    ApplicationError, ApplicationFailureCategory, ApplicationFailureSource, ClearActiveTaskOutcome,
    MoveCandidate, SetActiveTaskOutcome, TaskListItem, TrackerApplication, WorklogCursor,
    WorklogPage,
};
use tracker_client::{ClientReport, RefreshError, TrackerBackend};
use tracker_domain::{
    DailyNote, DailyNoteText, InactivityPeriod, NoteDate, Task, TaskId, TaskName, TrackingState,
    Worklog, WorklogId, WorklogSplitMove, WorklogTimes,
};
use tracker_remote::{RemoteApplication, RemoteError};
use tracker_storage::SqliteRepository;

pub(crate) use tracker_client::InactivePreview;

pub(crate) struct Backend {
    application: TrackerBackend,
    runtime: Runtime,
    requires_refresh: bool,
}

#[derive(Debug)]
pub(crate) struct BridgeError {
    pub message: String,
    pub kind: &'static str,
    pub uncertain: bool,
    pub requires_refresh: bool,
}

impl From<String> for BridgeError {
    fn from(message: String) -> Self {
        Self {
            message,
            kind: "general",
            uncertain: false,
            requires_refresh: false,
        }
    }
}

impl Backend {
    fn new(application: TrackerBackend) -> Result<Self, String> {
        let requires_refresh = application.is_remote();
        let runtime = Builder::new_current_thread()
            .enable_all()
            .build()
            .map_err(|error| error.to_string())?;
        Ok(Self {
            application,
            runtime,
            requires_refresh,
        })
    }

    pub fn local(application: TrackerApplication<SqliteRepository>) -> Result<Self, String> {
        Self::new(TrackerBackend::Local(application))
    }

    pub fn remote(endpoint: &str) -> Result<Self, String> {
        let application = RemoteApplication::disconnected(endpoint)
            .map_err(|error| error.to_string())?
            .with_coherent_task_views();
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

    /// Refreshes the task catalog and tracking state together.
    pub fn refresh_resources(&mut self) -> Result<(), BridgeError> {
        let result = self.runtime.block_on(self.application.refresh_task_list());
        self.record_refresh(&result);
        result.map_err(refresh_error)
    }

    /// Refreshes the task list with totals and returns the report's canonical cutoff.
    pub fn refresh_totals(
        &mut self,
        start: DateTime<Utc>,
        end: DateTime<Utc>,
        now: DateTime<Utc>,
    ) -> Result<super::ReportJson, BridgeError> {
        let result = self.runtime.block_on(
            self.application
                .refresh_task_list_with_totals(start, end, now),
        );
        self.record_refresh(&result);
        let report = result.map_err(refresh_error)?;
        Ok(super::ReportJson {
            rows: report_rows(&report)?,
            now: super::timestamp(report.now),
        })
    }

    fn record_refresh<T>(&mut self, result: &Result<T, RefreshError>) {
        if self.application.is_remote() {
            self.requires_refresh = result.is_err();
        }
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

    fn check_write(&self) -> Result<(), BridgeError> {
        if self.application.is_remote()
            && (self.requires_refresh
                || self
                    .application
                    .remote_application()
                    .is_some_and(|application| application.last_failure().is_some()))
        {
            return Err(BridgeError {
                message: "Refresh server state before changing tracker state".into(),
                kind: "unavailable",
                uncertain: false,
                requires_refresh: true,
            });
        }
        Ok(())
    }

    fn record_write_completion(&mut self) {
        self.requires_refresh |= self
            .application
            .remote_application()
            .is_some_and(|application| application.last_failure().is_some());
    }

    fn operation_error(&mut self, error: ApplicationError, write: bool) -> BridgeError {
        if !self.application.is_remote() {
            return local_error(error);
        }
        let failure = error.failure();
        let kind = operation_error_kind(&error);
        let uncertain = write
            && self
                .application
                .remote_application()
                .is_some_and(|application| application.last_write_attempted())
            && matches!(kind, "unavailable" | "protocol");
        self.requires_refresh |= write || matches!(kind, "unavailable" | "protocol");
        BridgeError {
            message: failure.message().to_owned(),
            kind,
            uncertain,
            requires_refresh: self.requires_refresh,
        }
    }

    /// Maps a failed remote worklog write, keeping the operation's own kind
    /// when `kind` recognizes the failure.
    fn remote_write_error(
        &mut self,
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

    fn task_operation_error(&mut self, error: ApplicationError) -> BridgeError {
        let kind = task_operation_error_kind(&error);
        let mut mapped = self.operation_error(error, true);
        if kind == "conflict" {
            mapped.kind = kind;
            mapped.uncertain = false;
            mapped.requires_refresh = true;
        }
        mapped
    }

    pub fn create_task(
        &mut self,
        name: TaskName,
        occurred_at: DateTime<Utc>,
    ) -> Result<Task, BridgeError> {
        self.check_write()?;
        let result = self
            .runtime
            .block_on(self.application.create_task(name, occurred_at));
        self.record_write_completion();
        result.map_err(|error| self.operation_error(error, true))
    }

    pub fn rename_task_with_expected_name(
        &mut self,
        task_id: TaskId,
        expected_name: TaskName,
        name: TaskName,
        occurred_at: DateTime<Utc>,
    ) -> Result<Task, BridgeError> {
        self.check_write()?;
        let result = self
            .runtime
            .block_on(self.application.rename_task_with_expected_name(
                task_id,
                &expected_name,
                name,
                occurred_at,
            ));
        self.record_write_completion();
        result.map_err(|error| self.task_operation_error(error))
    }

    /// Test fixtures start or switch tracking without a reviewed active worklog.
    #[cfg(test)]
    pub fn set_active_task(
        &mut self,
        task_id: TaskId,
        occurred_at: DateTime<Utc>,
    ) -> Result<SetActiveTaskOutcome, BridgeError> {
        self.check_write()?;
        let result = self
            .runtime
            .block_on(self.application.set_active_task(task_id, occurred_at));
        self.record_write_completion();
        result.map_err(|error| self.operation_error(error, true))
    }

    pub fn clear_active_task(
        &mut self,
        worklog_id: WorklogId,
        occurred_at: DateTime<Utc>,
    ) -> Result<ClearActiveTaskOutcome, BridgeError> {
        self.check_write()?;
        let result = self
            .runtime
            .block_on(self.application.clear_active_task(worklog_id, occurred_at));
        self.record_write_completion();
        result.map_err(|error| self.operation_error(error, true))
    }

    pub fn preview_inactive_tasks(
        &mut self,
        as_of: DateTime<Utc>,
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
        self.check_write()?;
        let result = self
            .runtime
            .block_on(self.application.archive_inactive_tasks(preview));
        self.record_write_completion();
        result.map_err(|error| {
            if self.application.is_remote() {
                self.operation_error(error, true)
            } else {
                let mut mapped = local_archive_error(error);
                mapped.requires_refresh = true;
                mapped
            }
        })
    }

    pub fn correct_worklog(
        &mut self,
        id: WorklogId,
        expected: WorklogTimes,
        replacement: WorklogTimes,
        occurred_at: DateTime<Utc>,
    ) -> Result<Worklog, BridgeError> {
        let result = self.runtime.block_on(self.application.correct_worklog(
            id,
            expected,
            replacement,
            occurred_at,
        ));
        self.record_write_completion();
        result.map_err(|error| {
            if !self.application.is_remote() {
                return correction_error(error);
            }
            self.remote_write_error(error, correction_error_kind)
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
        self.record_write_completion();
        result.map_err(|error| self.move_error(error, destination_task_id))
    }

    /// Splits the reviewed worklog; the later half gets a new identifier.
    pub fn split_worklog(
        &mut self,
        reviewed: &Worklog,
        at: DateTime<Utc>,
        movement: Option<WorklogSplitMove>,
        occurred_at: DateTime<Utc>,
    ) -> Result<(Worklog, Worklog), BridgeError> {
        let result = self.runtime.block_on(self.application.split_worklog(
            reviewed,
            at,
            WorklogId::generate(),
            movement,
            occurred_at,
        ));
        self.record_write_completion();
        // A split reports failures with the move error kinds on purpose, so both apps handle
        // split and move failures the same way.
        result.map_err(|error| match movement {
            // The remote client rejects an invalid split before sending it,
            // so the cached state is still current.
            _ if matches!(error, ApplicationError::InvalidWorklogSplit(_)) => {
                error.failure().message().to_owned().into()
            }
            Some(movement) => self.move_error(error, movement.destination_task_id),
            None if self.application.is_remote() => self.remote_write_error(error, move_error_kind),
            None => move_error(error),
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
        self.record_write_completion();
        result.map_err(|error| {
            if !self.application.is_remote() {
                return deletion_error(error);
            }
            self.remote_write_error(error, deletion_error_kind)
        })
    }

    fn move_error(&mut self, error: ApplicationError, destination: TaskId) -> BridgeError {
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
        occurred_at: DateTime<Utc>,
    ) -> Result<SetActiveTaskOutcome, BridgeError> {
        self.check_write()?;
        let result = self.runtime.block_on(
            self.application
                .start_tracking_if_idle(task_id, occurred_at),
        );
        self.record_write_completion();
        result.map_err(|error| self.operation_error(error, true))
    }

    /// Rejects a tracking command when the reviewed active worklog no longer matches.
    pub fn set_active_task_if_active(
        &mut self,
        task_id: TaskId,
        expected: Option<WorklogId>,
        occurred_at: DateTime<Utc>,
    ) -> Result<SetActiveTaskOutcome, BridgeError> {
        self.check_write()?;
        let result = self
            .runtime
            .block_on(self.application.set_active_task_with_expected_active(
                task_id,
                expected,
                occurred_at,
            ));
        self.record_write_completion();
        result.map_err(|error| {
            if !self.application.is_remote()
                && matches!(error, ApplicationError::TrackingStateChanged)
            {
                BridgeError {
                    message: "Tracking state changed. Refresh and retry.".into(),
                    kind: "conflict",
                    uncertain: false,
                    requires_refresh: true,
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
        occurred_at: DateTime<Utc>,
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
    /// uncertain. Only an unreachable server or an invalid response asks for
    /// a refresh of the other resources, as for any other request.
    fn daily_note_error(&mut self, error: ApplicationError, write: bool) -> BridgeError {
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
        self.requires_refresh |= remote_failure;
        BridgeError {
            message: failure.message().to_owned(),
            kind,
            uncertain,
            requires_refresh: remote_failure,
        }
    }

    pub fn worklogs_for_task(
        &mut self,
        task_id: TaskId,
        cursor: Option<&WorklogCursor>,
    ) -> Result<WorklogPage, ApplicationError> {
        self.runtime
            .block_on(self.application.worklogs_for_task(task_id, cursor))
    }
    pub fn history_error(&mut self, error: ApplicationError) -> BridgeError {
        self.operation_error(error, false)
    }

    pub fn archive_task_with_expected_name(
        &mut self,
        id: TaskId,
        expected_name: TaskName,
        at: DateTime<Utc>,
    ) -> Result<Task, BridgeError> {
        self.check_write()?;
        let result = self
            .runtime
            .block_on(
                self.application
                    .archive_task_with_expected_name(id, &expected_name, at),
            );
        self.record_write_completion();
        result.map_err(|error| self.archive_operation_error(error))
    }

    pub fn unarchive_task(&mut self, id: TaskId, at: DateTime<Utc>) -> Result<Task, BridgeError> {
        self.check_write()?;
        let result = self
            .runtime
            .block_on(self.application.unarchive_task(id, at));
        self.record_write_completion();
        result.map_err(|error| self.archive_operation_error(error))
    }

    fn archive_operation_error(&mut self, error: ApplicationError) -> BridgeError {
        if !self.application.is_remote() {
            return local_archive_error(error);
        }
        self.requires_refresh = true;
        let mut mapped = archive_error(&error);
        mapped.uncertain &= self
            .application
            .remote_application()
            .is_some_and(|application| application.last_write_attempted());
        mapped.requires_refresh = true;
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
                duration_microseconds: row.duration.num_microseconds().ok_or_else(|| {
                    BridgeError::from("Report duration exceeds the supported range".to_owned())
                })?,
            })
        })
        .collect()
}

fn remote_read_error(error: RemoteError) -> BridgeError {
    BridgeError {
        message: error.to_string(),
        kind: remote_error_kind(&error),
        uncertain: false,
        requires_refresh: true,
    }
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
        mapped.requires_refresh = true;
    }
    mapped
}

fn local_move_error(
    application: &TrackerBackend,
    error: ApplicationError,
    destination_task_id: TaskId,
) -> BridgeError {
    let mut mapped = move_error(error);
    if mapped.kind == "general"
        && !mapped.requires_refresh
        && application
            .task(destination_task_id)
            .is_none_or(|task| task.is_archived())
    {
        mapped.kind = "destination_unavailable";
        mapped.requires_refresh = true;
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
    BridgeError {
        message: failure.message().to_owned(),
        kind,
        uncertain: kind != "conflict"
            && matches!(
                failure.source(),
                ApplicationFailureSource::RemoteUnavailable
                    | ApplicationFailureSource::RemoteProtocol
            ),
        requires_refresh: failure.recovery_failed()
            || matches!(kind, "conflict" | "task_active" | "task_not_found"),
    }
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
    BridgeError {
        message: error.failure().message().to_owned(),
        kind,
        uncertain: false,
        requires_refresh: kind == "worklog_changed",
    }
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
    let failure = error.failure();
    let kind = deletion_error_kind(&error);
    BridgeError {
        message: failure.message().to_owned(),
        kind: kind.unwrap_or("general"),
        uncertain: false,
        requires_refresh: failure.recovery_failed() || kind.is_some(),
    }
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
    let failure = error.failure();
    BridgeError {
        message: failure.message().to_owned(),
        kind: move_error_kind(&error).unwrap_or("general"),
        uncertain: false,
        requires_refresh: failure.recovery_failed()
            || matches!(
                failure.category(),
                ApplicationFailureCategory::WorklogNotFound
                    | ApplicationFailureCategory::WorklogChanged
                    | ApplicationFailureCategory::TaskNotFound
            ),
    }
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
mod archive_mapping_tests {
    use super::*;
    use tracker_application::RepositoryError;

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
            assert!(mapped.requires_refresh);
            assert!(mapped.uncertain);
        }
        let storage = ApplicationError::TaskRecovery(RepositoryError::Backend {
            message: "read failed".into(),
        });
        let mapped = local_archive_error(storage);
        assert_eq!(mapped.kind, "general");
        assert!(mapped.requires_refresh);
        assert!(mapped.uncertain);
        let write_failure =
            local_archive_error(ApplicationError::Repository(RepositoryError::Backend {
                message: "write failed".into(),
            }));
        assert_eq!(write_failure.kind, "general");
        assert!(!write_failure.requires_refresh);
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
