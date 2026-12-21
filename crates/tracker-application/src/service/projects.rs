//! Project queries and commands.

use chrono::{DateTime, Utc};
use tracker_domain::{Project, ProjectId, ProjectName};

use super::{TrackerApplication, canonical_timestamp};
use crate::{ApplicationError, TrackerRepository};

impl<R: TrackerRepository> TrackerApplication<R> {
    /// Every project, archived ones included, ordered by identifier.
    ///
    /// Projects are not cached, so each call reads the repository.
    pub fn projects(&self) -> Result<Vec<Project>, ApplicationError> {
        Ok(self.repository.projects()?)
    }

    /// Creates a project. Fails when another project, archived or not, has
    /// the same name ignoring case.
    pub fn create_project(
        &mut self,
        name: ProjectName,
        occurred_at: DateTime<Utc>,
    ) -> Result<Project, ApplicationError> {
        let project = Project::create(
            ProjectId::generate(),
            name,
            canonical_timestamp(occurred_at),
        );
        self.repository.create_project(&project)?;
        Ok(project)
    }

    /// Renames a project under the name rule of
    /// [`TrackerApplication::create_project`].
    ///
    /// `expected_name` is the name the user saw. The write fails when the
    /// stored name differs.
    pub fn rename_project(
        &mut self,
        id: ProjectId,
        expected_name: &ProjectName,
        name: ProjectName,
        occurred_at: DateTime<Utc>,
    ) -> Result<Project, ApplicationError> {
        Ok(self.repository.compare_and_rename_project(
            id,
            expected_name,
            name,
            canonical_timestamp(occurred_at),
        )?)
    }
}
