//! Shared operations for clients that select one local or remote backend.

use jiff::{SignedDuration, Timestamp};
use tracker_application::{
    ApplicationError, MoveCandidate, SearchedProject, TaskListItem, TaskOrdering,
    TrackerApplication,
};
use tracker_domain::{Task, TaskId, TrackingState};
use tracker_remote::{InactiveTaskPreview, RemoteApplication, RemoteError};
use tracker_storage::SqliteRepository;

/// The backend selected by a client. Remote failures never select local storage.
#[expect(
    clippy::large_enum_variant,
    reason = "a process holds one backend, so the unused bytes don't add up"
)]
pub enum TrackerBackend {
    Local(TrackerApplication<SqliteRepository>),
    Remote(Box<RemoteApplication>),
}

/// A refresh failure retains its local or transport origin for client policies.
#[derive(Debug, thiserror::Error)]
pub enum RefreshError {
    #[error(transparent)]
    Local(#[from] ApplicationError),
    #[error(transparent)]
    Remote(#[from] RemoteError),
}

impl RefreshError {
    pub fn into_application_error(self) -> ApplicationError {
        match self {
            Self::Local(error) => error,
            Self::Remote(error) if error.is_unavailable() => {
                ApplicationError::RemoteUnavailable(error.to_string())
            }
            Self::Remote(RemoteError::IncompatibleServer(message)) => {
                ApplicationError::IncompatibleServer(message)
            }
            Self::Remote(error) => ApplicationError::RemoteProtocol(error.to_string()),
        }
    }
}

/// Report rows remain useful when task metadata cannot be loaded.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ClientReportRow {
    pub task_id: TaskId,
    pub duration: SignedDuration,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ClientReport {
    pub rows: Vec<ClientReportRow>,
    pub total: SignedDuration,
    pub now: Timestamp,
}

/// The reviewed inactive candidates, retained for later confirmation.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum InactivePreview {
    Local {
        as_of: Timestamp,
        period: tracker_domain::InactivityPeriod,
        tasks: Vec<Task>,
    },
    Remote {
        preview: InactiveTaskPreview,
        tasks: Vec<Task>,
    },
}

impl InactivePreview {
    pub fn as_of(&self) -> Timestamp {
        match self {
            Self::Local { as_of, .. } => *as_of,
            Self::Remote { preview, .. } => preview.as_of(),
        }
    }

    pub fn days(&self) -> u32 {
        match self {
            Self::Local { period, .. } => period.days(),
            Self::Remote { preview, .. } => preview.inactive_days(),
        }
    }

    pub fn tasks(&self) -> &[Task] {
        match self {
            Self::Local { tasks, .. } | Self::Remote { tasks, .. } => tasks,
        }
    }
}

mod daily_notes;
mod day_overview;
mod projects;
mod reports;
mod tasks;
mod tracking;
mod worklogs;

impl TrackerBackend {
    pub fn remote_application(&self) -> Option<&RemoteApplication> {
        match self {
            Self::Local(_) => None,
            Self::Remote(application) => Some(application),
        }
    }

    pub fn remote(endpoint: &str) -> Result<Self, RemoteError> {
        RemoteApplication::disconnected(endpoint)
            .map(|application| Self::Remote(Box::new(application)))
    }

    pub fn is_remote(&self) -> bool {
        matches!(self, Self::Remote(_))
    }

    pub fn tasks(&self, ordering: TaskOrdering) -> Vec<TaskListItem> {
        match self {
            Self::Local(application) => application.tasks(ordering),
            Self::Remote(application) => application.tasks(ordering),
        }
    }

    pub fn task(&self, id: TaskId) -> Option<&Task> {
        match self {
            Self::Local(application) => application.task(id),
            Self::Remote(application) => application.task(id),
        }
    }

    pub fn current_tracking(&self) -> &TrackingState {
        match self {
            Self::Local(application) => application.current_tracking(),
            Self::Remote(application) => application.current_tracking(),
        }
    }

    pub fn move_candidates(&self, source: TaskId, query: &str) -> Vec<MoveCandidate> {
        match self {
            Self::Local(application) => application.move_candidates(source, query),
            Self::Remote(application) => application.move_candidates(source, query),
        }
    }

    /// Non-archived task IDs matching the query, in search order.
    pub fn search_active_tasks(&self, query: &str, searched: SearchedProject) -> Vec<TaskId> {
        match self {
            Self::Local(application) => application.search_active_tasks(query, searched),
            Self::Remote(application) => application.search_active_tasks(query, searched),
        }
    }

    /// Returns the task catalog, or `None` before a remote backend has read it.
    pub fn task_observation(&self) -> Option<Vec<TaskListItem>> {
        match self {
            Self::Local(application) => Some(application.tasks(TaskOrdering::default())),
            Self::Remote(application) => application.task_observation().map(<[_]>::to_vec),
        }
    }

    /// Returns the tracking state, or `None` before a remote backend has read it.
    pub fn tracking_observation(&self) -> Option<TrackingState> {
        match self {
            Self::Local(application) => Some(application.current_tracking().clone()),
            Self::Remote(application) => application.tracking_observation().cloned(),
        }
    }

    pub async fn check_connection(&mut self) -> Result<(), RemoteError> {
        match self {
            Self::Local(_) => Ok(()),
            Self::Remote(application) => application.check_connection().await,
        }
    }

    pub async fn refresh_task_list(&mut self) -> Result<(), RefreshError> {
        match self {
            Self::Local(application) => {
                application.refresh_task_list().map_err(RefreshError::Local)
            }
            Self::Remote(application) => application
                .refresh_task_list()
                .await
                .map_err(RefreshError::Remote),
        }
    }

    pub async fn read_task(&mut self, id: TaskId) -> Result<TaskListItem, ApplicationError> {
        match self {
            Self::Local(application) => application
                .read_task_item(id)?
                .ok_or_else(|| tracker_application::RepositoryError::TaskNotFound { id }.into()),
            Self::Remote(application) => application.read_task_item(id).await,
        }
    }
}
