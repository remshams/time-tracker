use std::ffi::c_char;

use serde::Serialize;
use serde_json::{Value, json};
use tracker_domain::{Project, ProjectName};

use crate::Bridge;
use crate::backend::BridgeError;
use crate::ffi::{ResourceJson, read_text, with_bridge};

#[derive(Serialize)]
struct ProjectJson {
    id: String,
    name: String,
    archived: bool,
}

impl From<&Project> for ProjectJson {
    fn from(project: &Project) -> Self {
        Self {
            id: project.id().to_string(),
            name: project.name().as_str().to_owned(),
            archived: project.is_archived(),
        }
    }
}

fn project_result(project: &Project) -> Value {
    json!({ "project": ProjectJson::from(project) })
}

unsafe fn read_project_name(
    pointer: *const c_char,
    message: &str,
) -> Result<ProjectName, BridgeError> {
    // SAFETY: The caller supplies a valid C string or null.
    let name = unsafe { read_text::<String>(pointer, message) }?;
    ProjectName::new(&name).map_err(|error| BridgeError::from(error.to_string()))
}

/// Returns every project, archived ones included, ordered by ID, or null
/// before the first read of the task list. `tt_bridge_refresh_resources` and
/// `tt_bridge_refresh_totals` load the projects with the tasks.
///
/// # Safety
/// `bridge` must be live and uniquely accessed. Free the returned owned string.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tt_bridge_projects(bridge: *mut Bridge) -> *mut c_char {
    // SAFETY: The caller supplies exclusive access to a live bridge or null.
    unsafe {
        with_bridge(bridge, |bridge| {
            Ok(bridge
                .application
                .project_observation()
                .map(|projects| ResourceJson {
                    value: projects.iter().map(ProjectJson::from).collect::<Vec<_>>(),
                }))
        })
    }
}

/// Creates a project. Fails when another project, archived or not, has the
/// same name ignoring case.
///
/// # Safety
/// `bridge` must be live and uniquely accessed. Strings must be null or valid
/// C strings. Free the result with `tt_bridge_string_free`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tt_bridge_create_project_at(
    bridge: *mut Bridge,
    name: *const c_char,
    occurred_at: *const c_char,
) -> *mut c_char {
    // SAFETY: The caller supplies exclusive access to a live bridge or null,
    // and valid C strings or null.
    unsafe {
        with_bridge(bridge, |bridge| {
            let name = read_project_name(name, "Invalid project name")?;
            let occurred_at = read_text(occurred_at, "Invalid creation timestamp")?;
            let project = bridge.application.create_project(name, occurred_at)?;
            Ok(project_result(&project))
        })
    }
}

/// Renames a project only if its stored name still matches the reviewed name.
///
/// # Safety
/// `bridge` must be live and uniquely accessed. Strings must be null or valid
/// C strings. Free the result with `tt_bridge_string_free`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tt_bridge_rename_project_with_expected_name_at(
    bridge: *mut Bridge,
    project_id: *const c_char,
    expected_name: *const c_char,
    name: *const c_char,
    occurred_at: *const c_char,
) -> *mut c_char {
    // SAFETY: The caller supplies exclusive access to a live bridge or null,
    // and valid C strings or null.
    unsafe {
        with_bridge(bridge, |bridge| {
            let project_id = read_text(project_id, "Invalid project ID")?;
            let expected_name = read_project_name(expected_name, "Invalid reviewed project name")?;
            let name = read_project_name(name, "Invalid project name")?;
            let occurred_at = read_text(occurred_at, "Invalid rename timestamp")?;
            let project = bridge.application.rename_project_with_expected_name(
                project_id,
                expected_name,
                name,
                occurred_at,
            )?;
            Ok(project_result(&project))
        })
    }
}
