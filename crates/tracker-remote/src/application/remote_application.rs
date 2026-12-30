//! The remote application: one type over the clients of each area, with the
//! shared connection, task-list read and recovery after writes. The operations
//! of each area are in that area's file.

use super::decoding::{TaskListState, validate_report_tasks};
use super::projects::ProjectsClient;
use super::{
    ApplicationError, RemoteError, RemoteFailureKind, RemoteSession, ReportsClient,
    TaskListStateDto, TasksClient, Timestamp, TrackingClient, WorklogsClient, WriteGuard,
    decode_task_list_state, map_application_error,
};

/// Coordinates remote tracker workflows across resource clients.
pub struct RemoteApplication {
    pub(super) session: RemoteSession,
    pub(super) tasks: TasksClient,
    pub(super) tracking: TrackingClient,
    pub(super) worklogs: WorklogsClient,
    pub(super) reports: ReportsClient,
    pub(super) projects: ProjectsClient,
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
        .and_then(|state| validate_report_tasks(&dto.totals, &state.items).map(|()| state))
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

    pub(super) fn guard() -> WriteGuard {
        WriteGuard {
            request_id: uuid::Uuid::now_v7().to_string(),
        }
    }

    pub(super) async fn finish_mutation<T>(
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
}
