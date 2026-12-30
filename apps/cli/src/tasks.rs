use std::collections::HashSet;

use jiff::Timestamp;
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use tracker_application::task_search::search_tasks;
use tracker_application::{TaskListItem, TaskOrdering};
use tracker_client::TrackerBackend;
use tracker_domain::{Project, ProjectId, TaskId, TaskName};
use tracker_protocol::TaskDto;
use tracker_remote::InactiveTaskPreview;

use crate::args::{TaskSort, TaskState, Tasks};
use crate::backend::Backend;
use crate::{CliError, projects, read_json};

/// One task with its latest work start and project name, as `tasks list` prints it.
#[derive(Serialize)]
struct TaskItemOutput<'a> {
    task: TaskDto,
    #[serde(with = "tracker_protocol::timestamp::optional_serde_text")]
    latest_work_start: Option<Timestamp>,
    project_name: Option<&'a str>,
}

impl<'a> TaskItemOutput<'a> {
    fn new(item: &TaskListItem, projects: &'a [Project]) -> Self {
        Self {
            task: TaskDto::from(&item.task),
            latest_work_start: item.latest_work_start,
            project_name: projects::name(projects, item.task.project_id()),
        }
    }
}

#[derive(Debug, Serialize, Deserialize)]
#[serde(tag = "mode", rename_all = "snake_case", deny_unknown_fields)]
pub(crate) enum PreviewToken {
    Local {
        backend: String,
        #[serde(with = "tracker_protocol::timestamp::serde_text")]
        as_of: Timestamp,
        task_ids: Vec<String>,
    },
    Remote {
        backend: String,
        preview: InactiveTaskPreview,
    },
}

/// A task command that passed validation and is ready to run against the backend.
#[derive(Debug)]
pub(crate) enum Request {
    /// A bulk archive whose preview token was already read and matched to the backend.
    ArchiveInactive(PreviewToken),
    /// A create, rename, archive, restore, or project move of one task.
    Change(TaskChange),
    /// A task read or inactive-task preview.
    Read(Tasks),
}

/// A single-task change. Names were already trimmed and checked.
#[derive(Debug)]
pub(crate) enum TaskChange {
    Create {
        name: TaskName,
        project_id: Option<ProjectId>,
    },
    Rename {
        task_id: TaskId,
        name: TaskName,
    },
    Archive(TaskId),
    Restore(TaskId),
    /// Moves the task to a project, or out of its project for `None`.
    SetProject {
        task_id: TaskId,
        project_id: Option<ProjectId>,
    },
}

pub(crate) fn validate(
    command: Tasks,
    identity: &str,
    now: Timestamp,
) -> Result<Request, CliError> {
    Ok(match command {
        Tasks::ArchiveInactive { preview, .. } => {
            Request::ArchiveInactive(archive_request(&preview, identity, now)?)
        }
        Tasks::Create { name, project } => Request::Change(TaskChange::Create {
            name: task_name(&name)?,
            project_id: project,
        }),
        Tasks::Rename { task_id, name } => Request::Change(TaskChange::Rename {
            task_id,
            name: task_name(&name)?,
        }),
        Tasks::Archive { task_id } => Request::Change(TaskChange::Archive(task_id)),
        Tasks::Restore { task_id } => Request::Change(TaskChange::Restore(task_id)),
        Tasks::SetProject {
            task_id,
            project_id,
            ..
        } => Request::Change(TaskChange::SetProject {
            task_id,
            project_id,
        }),
        command => Request::Read(command),
    })
}

fn task_name(name: &str) -> Result<TaskName, CliError> {
    TaskName::new(name).map_err(CliError::input)
}

/// Reads the preview token, possibly from `@PATH`, once and matches it to the backend.
fn archive_request(
    preview: &str,
    identity: &str,
    now: Timestamp,
) -> Result<PreviewToken, CliError> {
    let token: PreviewToken = read_json(preview)?;
    validate_preview(&token, identity)?;
    if let PreviewToken::Local { as_of, .. } = &token
        && now < *as_of
    {
        return Err(CliError::input(
            "archive time must not precede preview time",
        ));
    }
    Ok(token)
}

fn validate_preview(token: &PreviewToken, identity: &str) -> Result<(), CliError> {
    let backend = match token {
        PreviewToken::Local {
            backend, task_ids, ..
        } => {
            validate_local_candidates(task_ids)?;
            if !identity.starts_with("local:") {
                return Err(CliError::input("local preview requires a local database"));
            }
            backend
        }
        PreviewToken::Remote { backend, preview } => {
            validate_remote_period(preview)?;
            if !identity.starts_with("remote:") {
                return Err(CliError::input("remote preview requires a server"));
            }
            backend
        }
    };
    if backend != identity {
        return Err(CliError::input("preview belongs to a different backend"));
    }
    Ok(())
}

fn validate_local_candidates(task_ids: &[String]) -> Result<(), CliError> {
    let mut seen = HashSet::new();
    for id in task_ids {
        let id: TaskId = id.parse().map_err(CliError::input)?;
        if !seen.insert(id) {
            return Err(CliError::input("preview contains duplicate task IDs"));
        }
    }
    Ok(())
}

/// Rejects remote previews outside the CLI's fixed period before opening a connection.
///
/// `tracker-remote` validates the rest of the token while deserializing it.
fn validate_remote_period(preview: &InactiveTaskPreview) -> Result<(), CliError> {
    let days = tracker_domain::InactivityPeriod::default().days();
    if preview.inactive_days() != days {
        return Err(CliError::input(format!(
            "remote preview must use the {days}-day period"
        )));
    }
    Ok(())
}

pub(crate) async fn execute(
    backend: &mut Backend,
    request: Request,
    now: Timestamp,
) -> Result<Value, CliError> {
    match request {
        Request::ArchiveInactive(token) => archive(backend, token).await,
        Request::Change(change) => change_task(backend, change, now).await,
        Request::Read(command) => read(backend, command, now).await,
    }
}

async fn read(backend: &mut Backend, command: Tasks, now: Timestamp) -> Result<Value, CliError> {
    match command {
        Tasks::List {
            state,
            sort,
            search,
            project,
        } => {
            if let TrackerBackend::Remote(app) = &mut backend.kind {
                app.refresh_task_list().await.map_err(CliError::remote)?;
            }
            list(backend, state, sort, search.as_deref(), project)
        }
        Tasks::Get { task_id } => {
            if let TrackerBackend::Remote(app) = &mut backend.kind {
                let resource = app.read_task(task_id).await.map_err(CliError::remote)?;
                return crate::json(resource.task);
            }
            get(backend, task_id)
        }
        Tasks::PreviewInactive => preview(backend, now).await,
        _ => unreachable!("validate turns task changes and bulk archive into their own requests"),
    }
}

fn get(backend: &Backend, task_id: TaskId) -> Result<Value, CliError> {
    let item = backend
        .tasks(TaskOrdering::RecentlyCreated)
        .into_iter()
        .find(|item| item.task.id() == task_id)
        .ok_or_else(|| {
            CliError::application(
                tracker_application::RepositoryError::TaskNotFound { id: task_id }.into(),
            )
        })?;
    crate::json(TaskDto::from(&item))
}

async fn change_task(
    backend: &mut Backend,
    change: TaskChange,
    now: Timestamp,
) -> Result<Value, CliError> {
    let task = match change {
        TaskChange::Create { name, project_id } => {
            backend.create_task_in_project(name, project_id, now).await
        }
        TaskChange::Rename { task_id, name } => backend.rename_task(task_id, name, now).await,
        TaskChange::Archive(task_id) => backend.archive_task(task_id, now).await,
        TaskChange::Restore(task_id) => backend.unarchive_task(task_id, now).await,
        TaskChange::SetProject {
            task_id,
            project_id,
        } => {
            let current = backend.read_task(task_id).await?.task.project_id();
            backend
                .move_task_to_project(task_id, current, project_id, now)
                .await
        }
    }?;
    crate::json(TaskDto::from(&task))
}

fn list(
    backend: &Backend,
    state: TaskState,
    sort: TaskSort,
    search: Option<&str>,
    project: Option<ProjectId>,
) -> Result<Value, CliError> {
    let projects = backend.projects();
    if let Some(id) = project
        && !projects.iter().any(|project| project.id() == id)
    {
        return Err(projects::not_found(id));
    }
    let ordering = match sort {
        TaskSort::Worked => TaskOrdering::RecentlyWorked,
        TaskSort::Updated => TaskOrdering::RecentlyUpdated,
        TaskSort::Created => TaskOrdering::RecentlyCreated,
    };
    let mut items = backend.tasks(ordering);
    items.retain(|item| match state {
        TaskState::Active => !item.task.is_archived(),
        TaskState::Archived => item.task.is_archived(),
        TaskState::All => true,
    });
    if project.is_some() {
        items.retain(|item| item.task.project_id() == project);
    }
    if let Some(query) = search {
        items = search_tasks(items, query, |item| (&item.task, item.latest_work_start));
    }
    let tasks: Vec<_> = items
        .iter()
        .map(|item| TaskItemOutput::new(item, projects))
        .collect();
    Ok(json!({"tasks": tasks}))
}

/// Captures the eligible candidate set and backend identity for later confirmation.
async fn preview(backend: &mut Backend, as_of: Timestamp) -> Result<Value, CliError> {
    let (count, tasks, token) = match backend
        .preview_inactive_tasks(as_of, tracker_domain::InactivityPeriod::default())
        .await?
    {
        tracker_client::InactivePreview::Local { tasks, .. } => {
            let token = PreviewToken::Local {
                backend: backend.identity.clone(),
                as_of,
                task_ids: tasks.iter().map(|task| task.id().to_string()).collect(),
            };
            (tasks.len(), tasks, token)
        }
        tracker_client::InactivePreview::Remote { preview, tasks } => {
            let count = preview.count();
            let token = PreviewToken::Remote {
                backend: backend.identity.clone(),
                preview,
            };
            (count, tasks, token)
        }
    };
    Ok(
        json!({"count": count, "tasks": tasks.iter().map(TaskDto::from).collect::<Vec<_>>(), "preview": token}),
    )
}

/// Archives the candidates of a preview that `validate` already matched to this backend.
async fn archive(backend: &mut Backend, token: PreviewToken) -> Result<Value, CliError> {
    let count = match (&mut backend.kind, token) {
        (
            TrackerBackend::Local(app),
            PreviewToken::Local {
                task_ids, as_of, ..
            },
        ) => {
            let ids = task_ids
                .iter()
                .map(|id| id.parse())
                .collect::<Result<Vec<TaskId>, _>>()
                .map_err(CliError::input)?;
            app.archive_inactive_tasks(&ids, as_of)
                .map_err(CliError::application)?
                .len()
        }
        (TrackerBackend::Remote(app), PreviewToken::Remote { preview, .. }) => app
            .archive_inactive_tasks(&preview)
            .await
            .map_err(CliError::application)?,
        _ => unreachable!("validate rejects previews for the other backend kind"),
    };
    Ok(json!({"archived_count": count}))
}
