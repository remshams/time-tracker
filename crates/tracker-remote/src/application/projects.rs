//! Project writes and the projects of the last task-list or range read.

use jiff::Timestamp;
use reqwest::Method;
use tracker_domain::{Project, ProjectId, ProjectName};
use tracker_protocol::{CreateProjectRequest, ProjectChangeRequest};

use super::decoding::project_result;
use super::{ApplicationError, RemoteApplication, RemoteSession, canonical, protocol_failure};

/// Keeps every project, ordered by ID, from the last read that returned
/// them, and sends project writes.
#[derive(Default)]
pub(super) struct ProjectsClient {
    projects: Vec<Project>,
}

impl ProjectsClient {
    pub(super) fn projects(&self) -> &[Project] {
        &self.projects
    }

    /// Replaces the projects with a decoded list, which is ordered by ID.
    pub(super) fn adopt(&mut self, projects: Vec<Project>) {
        self.projects = projects;
    }

    pub(super) async fn create_project(
        &mut self,
        session: &mut RemoteSession,
        id: ProjectId,
        body: &CreateProjectRequest,
    ) -> Result<Project, ApplicationError> {
        session
            .mutation(
                Method::POST,
                "v1/projects",
                body,
                &body.guard,
                None,
                |result| {
                    let project = project_result(result, id)?;
                    if project.name().as_str() != body.name
                        || project.is_archived()
                        || project.created_at() != body.occurred_at
                        || project.updated_at() != body.occurred_at
                    {
                        return Err(protocol_failure("created project contradicts command"));
                    }
                    Ok(project)
                },
            )
            .await
    }

    pub(super) async fn change_project(
        &mut self,
        session: &mut RemoteSession,
        id: ProjectId,
        body: &ProjectChangeRequest,
    ) -> Result<Project, ApplicationError> {
        session
            .mutation(
                Method::PATCH,
                &format!("v1/projects/{id}"),
                body,
                body.guard(),
                None,
                |result| {
                    let project = project_result(result, id)?;
                    let valid = match body {
                        ProjectChangeRequest::Rename { name, .. } => {
                            project.name().as_str() == name
                        }
                    };
                    if !valid {
                        return Err(protocol_failure("project result contradicts command"));
                    }
                    Ok(project)
                },
            )
            .await
    }
}

impl RemoteApplication {
    /// Every project, archived ones included, ordered by ID, from the last
    /// read that returned the task list or a worklog range.
    pub fn projects(&self) -> &[Project] {
        self.projects.projects()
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
}
