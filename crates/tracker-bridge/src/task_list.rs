use std::ffi::c_char;

use serde::Serialize;
use tracker_domain::TrackingState;

use crate::Bridge;
use crate::backend::Backend;
use crate::failure::BridgeError;
use crate::ffi::with_bridge;
use crate::projects::ProjectJson;
use crate::tasks::{TaskJson, task_json};
use crate::tracking::active_worklog_json;
use crate::worklogs::WorklogJson;

/// The tasks, projects and running worklog of one coherent read.
#[derive(Serialize)]
pub(super) struct TaskListJson {
    tasks: Vec<TaskJson>,
    /// Every project, archived ones included, ordered by ID.
    projects: Vec<ProjectJson>,
    /// The running worklog, or null while no timer runs.
    active: Option<WorklogJson>,
}

impl TaskListJson {
    /// The task list `application` holds, or `None` before its first read.
    pub(super) fn observed(application: &Backend) -> Option<Self> {
        let tasks = application.task_observation()?;
        let tracking = application.tracking_observation()?;
        Some(Self {
            tasks: tasks
                .iter()
                .map(|item| task_json(&item.task, item.latest_work_start))
                .collect(),
            projects: application
                .projects()
                .iter()
                .map(ProjectJson::from)
                .collect(),
            active: match tracking {
                TrackingState::Idle => None,
                TrackingState::Running { worklog } => Some(active_worklog_json(&worklog)),
            },
        })
    }

    /// The task list that a refresh of `application` just read.
    pub(super) fn refreshed(application: &Backend) -> Result<Self, BridgeError> {
        Self::observed(application).ok_or_else(|| "The task list was not loaded".to_owned().into())
    }
}

/// Refreshes the tasks, projects and tracking state as one coherent task list
/// and returns it.
///
/// # Safety
/// `bridge` must be live and uniquely accessed. Free the returned owned string.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tt_bridge_refresh_resources(bridge: *mut Bridge) -> *mut c_char {
    // SAFETY: The caller supplies exclusive access to a live bridge or null.
    unsafe {
        with_bridge(bridge, |bridge| {
            bridge.application.refresh_resources()?;
            TaskListJson::refreshed(&bridge.application)
        })
    }
}
