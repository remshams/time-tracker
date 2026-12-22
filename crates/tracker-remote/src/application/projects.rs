//! Project writes and the projects of the last task-list or range read.

use reqwest::Method;
use tracker_domain::{Project, ProjectId};
use tracker_protocol::{CreateProjectRequest, ProjectChangeRequest};

use super::decoding::project_result;
use super::{ApplicationError, RemoteSession, protocol_failure};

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
