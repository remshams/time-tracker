//! Project operations dispatched to the selected backend.

use jiff::Timestamp;
use tracker_application::ApplicationError;
use tracker_domain::{Project, ProjectId, ProjectName, Task, TaskId, TaskName};

use crate::TrackerBackend;

impl TrackerBackend {
    /// Every project, archived ones included, ordered by ID. The list comes
    /// from the last task-list or worklog range read, in the same snapshot
    /// as those tasks. A project write updates it too, unless the read that
    /// follows a remote write fails. A remote task read on its own can name a
    /// project that isn't listed yet.
    pub fn projects(&self) -> &[Project] {
        match self {
            Self::Local(application) => application.projects(),
            Self::Remote(application) => application.projects(),
        }
    }

    /// Creates a project. Fails when another project, archived or not, has
    /// the same name ignoring case.
    pub async fn create_project(
        &mut self,
        name: ProjectName,
        occurred_at: Timestamp,
    ) -> Result<Project, ApplicationError> {
        match self {
            Self::Local(application) => application.create_project(name, occurred_at),
            Self::Remote(application) => application.create_project(name, occurred_at).await,
        }
    }

    /// Renames a project while its stored name still equals `expected_name`.
    pub async fn rename_project(
        &mut self,
        id: ProjectId,
        expected_name: &ProjectName,
        name: ProjectName,
        occurred_at: Timestamp,
    ) -> Result<Project, ApplicationError> {
        match self {
            Self::Local(application) => {
                application.rename_project(id, expected_name, name, occurred_at)
            }
            Self::Remote(application) => {
                application
                    .rename_project(id, expected_name, name, occurred_at)
                    .await
            }
        }
    }

    /// Creates a task in `project_id`, or in no project for `None`. A
    /// missing or archived project fails and creates nothing.
    pub async fn create_task_in_project(
        &mut self,
        name: TaskName,
        project_id: Option<ProjectId>,
        occurred_at: Timestamp,
    ) -> Result<Task, ApplicationError> {
        match self {
            Self::Local(application) => {
                application.create_task_in_project(name, project_id, occurred_at)
            }
            Self::Remote(application) => {
                application
                    .create_task_in_project(name, project_id, occurred_at)
                    .await
            }
        }
    }

    /// Moves a task, and with it all its time, to `project_id`, or out of
    /// its project for `None`, while its stored project still equals
    /// `expected_project_id`.
    pub async fn move_task_to_project(
        &mut self,
        id: TaskId,
        expected_project_id: Option<ProjectId>,
        project_id: Option<ProjectId>,
        occurred_at: Timestamp,
    ) -> Result<Task, ApplicationError> {
        match self {
            Self::Local(application) => {
                application.move_task_to_project(id, expected_project_id, project_id, occurred_at)
            }
            Self::Remote(application) => {
                application
                    .move_task_to_project(id, expected_project_id, project_id, occurred_at)
                    .await
            }
        }
    }
}
