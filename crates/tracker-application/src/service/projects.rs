//! Project queries and commands.

use jiff::Timestamp;
use tracker_domain::{Project, ProjectId, ProjectName};

use super::{TrackerApplication, canonical_timestamp};
use crate::{ApplicationError, TrackerRepository};

impl<R: TrackerRepository> TrackerApplication<R> {
    /// Every project, archived ones included, ordered by identifier.
    ///
    /// The list comes from the last read that returned the task list or a
    /// worklog range, in the same snapshot as those tasks, and from this
    /// service's own project writes.
    pub fn projects(&self) -> &[Project] {
        &self.projects
    }

    /// Creates a project. Fails when another project, archived or not, has
    /// the same name ignoring case, and then refreshes the task list without
    /// discarding the original error.
    pub fn create_project(
        &mut self,
        name: ProjectName,
        occurred_at: Timestamp,
    ) -> Result<Project, ApplicationError> {
        self.create_project_with_id(ProjectId::generate(), name, occurred_at)
    }

    /// Creates a project with a caller-owned identifier. The rules of
    /// [`TrackerApplication::create_project`] apply.
    pub fn create_project_with_id(
        &mut self,
        id: ProjectId,
        name: ProjectName,
        occurred_at: Timestamp,
    ) -> Result<Project, ApplicationError> {
        let project = Project::create(id, name, canonical_timestamp(occurred_at));
        match self.repository.create_project(&project) {
            Ok(()) => {
                self.adopt_project(project.clone());
                Ok(project)
            }
            Err(error) => Err(self.write_failure_with_recovery(error.into())),
        }
    }

    /// Renames a project under the name rule of
    /// [`TrackerApplication::create_project`].
    ///
    /// `expected_name` is the name the user saw. The write fails when the
    /// stored name differs. On failure, refreshes the task list without
    /// discarding the original error.
    pub fn rename_project(
        &mut self,
        id: ProjectId,
        expected_name: &ProjectName,
        name: ProjectName,
        occurred_at: Timestamp,
    ) -> Result<Project, ApplicationError> {
        match self.repository.compare_and_rename_project(
            id,
            expected_name,
            name,
            canonical_timestamp(occurred_at),
        ) {
            Ok(project) => {
                self.adopt_project(project.clone());
                Ok(project)
            }
            Err(error) => Err(self.write_failure_with_recovery(error.into())),
        }
    }

    pub(super) fn adopt_projects(&mut self, mut projects: Vec<Project>) {
        projects.sort_by_key(Project::id);
        self.projects = projects;
    }

    fn adopt_project(&mut self, project: Project) {
        match self
            .projects
            .binary_search_by_key(&project.id(), Project::id)
        {
            Ok(index) => self.projects[index] = project,
            Err(index) => self.projects.insert(index, project),
        }
    }
}
