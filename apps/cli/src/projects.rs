use jiff::Timestamp;
use serde_json::{Value, json};
use tracker_application::RepositoryError;
use tracker_client::TrackerBackend;
use tracker_domain::{Project, ProjectId, ProjectName};
use tracker_protocol::ProjectDto;

use crate::CliError;
use crate::args::Projects;
use crate::backend::Backend;

/// A project command whose name was already trimmed and checked.
#[derive(Debug)]
pub(crate) enum Request {
    List,
    Create(ProjectName),
    Rename { id: ProjectId, name: ProjectName },
}

pub(crate) fn validate(command: Projects) -> Result<Request, CliError> {
    Ok(match command {
        Projects::List => Request::List,
        Projects::Create { name } => Request::Create(project_name(&name)?),
        Projects::Rename { project_id, name } => Request::Rename {
            id: project_id,
            name: project_name(&name)?,
        },
    })
}

fn project_name(name: &str) -> Result<ProjectName, CliError> {
    ProjectName::new(name).map_err(CliError::input)
}

pub(crate) async fn execute(
    backend: &mut Backend,
    request: Request,
    now: Timestamp,
) -> Result<Value, CliError> {
    let project = match request {
        Request::List => {
            let projects = read(backend).await?;
            return Ok(
                json!({"projects": projects.iter().map(ProjectDto::from).collect::<Vec<_>>()}),
            );
        }
        Request::Create(name) => backend.create_project(name, now).await?,
        Request::Rename { id, name } => {
            let current = read(backend)
                .await?
                .iter()
                .find(|project| project.id() == id)
                .map(|project| project.name().clone())
                .ok_or_else(|| not_found(id))?;
            backend.rename_project(id, &current, name, now).await?
        }
    };
    crate::json(ProjectDto::from(&project))
}

/// Every project. A server returns them with its task list; a local database
/// loaded them when it was opened.
async fn read(backend: &mut Backend) -> Result<&[Project], CliError> {
    if let TrackerBackend::Remote(app) = &mut backend.kind {
        app.refresh_task_list().await.map_err(CliError::remote)?;
    }
    Ok(backend.projects())
}

pub(crate) fn not_found(id: ProjectId) -> CliError {
    CliError::application(RepositoryError::ProjectNotFound { id }.into())
}

/// The name of a project from the read that also returned its tasks.
pub(crate) fn name(projects: &[Project], id: Option<ProjectId>) -> Option<&str> {
    projects
        .iter()
        .find(|project| Some(project.id()) == id)
        .map(|project| project.name().as_str())
}
