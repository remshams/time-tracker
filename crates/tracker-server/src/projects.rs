//! Project commands. The task-list reads return the projects.

use axum::Json;
use axum::extract::rejection::JsonRejection;
use axum::extract::{Path as RoutePath, State};
use tracker_protocol::{
    CreateProjectRequest, MutationDto, MutationResultDto, ProjectChangeRequest, ProjectDto,
};

use crate::core::{Shared, lock};
use crate::error::{ApiResult, fingerprint, payload, project_id, project_name};

/// Creates a project with the client's ID, as for tasks.
pub(super) async fn create_project(
    State(shared): State<Shared>,
    input: Result<Json<CreateProjectRequest>, JsonRejection>,
) -> ApiResult<MutationDto> {
    let request = payload(input)?;
    let id = project_id(&request.project_id)?;
    let name = project_name(&request.name)?;
    let key = fingerprint("POST /v1/projects", &request)?;
    let mut core = lock(&shared)?;
    let response = core.execute(&request.guard, key, |app| {
        let project = app.create_project_with_id(id, name, request.occurred_at)?;
        Ok(MutationResultDto::Project(ProjectDto::from(&project)))
    })?;
    Ok(Json(response))
}

/// Renames a project while its stored name still equals the reviewed one.
pub(super) async fn change_project(
    State(shared): State<Shared>,
    RoutePath(raw_id): RoutePath<String>,
    input: Result<Json<ProjectChangeRequest>, JsonRejection>,
) -> ApiResult<MutationDto> {
    let request = payload(input)?;
    let id = project_id(&raw_id)?;
    let key = fingerprint(&format!("PATCH /v1/projects/{raw_id}"), &request)?;
    let guard = request.guard().clone();
    let mut core = lock(&shared)?;
    let response = core.execute(&guard, key, |app| {
        let project = match request {
            ProjectChangeRequest::Rename {
                expected_name,
                name,
                occurred_at,
                ..
            } => app.rename_project(
                id,
                &project_name(&expected_name)?,
                project_name(&name)?,
                occurred_at,
            )?,
        };
        Ok(MutationResultDto::Project(ProjectDto::from(&project)))
    })?;
    Ok(Json(response))
}
