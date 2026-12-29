use std::ffi::c_char;

use serde::{Deserialize, Serialize};
use tracker_application::task_query::read_task_query;
use tracker_domain::ProjectName;

use crate::failure::BridgeError;
use crate::ffi::{parse, with_request};

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct QueryRequest {
    text: String,
    projects: Vec<NamedProject>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct NamedProject {
    id: String,
    name: String,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct QueryJson {
    task_name: String,
    project: Option<ProjectQueryJson>,
}

#[derive(Serialize)]
struct ProjectQueryJson {
    text: String,
    matches: Vec<ProjectMatchJson>,
}

#[derive(Serialize)]
struct ProjectMatchJson {
    project: Option<String>,
    text: String,
}

fn read(request: QueryRequest) -> Result<QueryJson, BridgeError> {
    let projects = request
        .projects
        .iter()
        .map(|project| {
            let name = ProjectName::new(&project.name)
                .map_err(|error| BridgeError::from(error.to_string()))?;
            Ok((parse(&project.id, "Invalid project ID")?, name))
        })
        .collect::<Result<Vec<_>, BridgeError>>()?;
    let query = read_task_query(&request.text, &projects);
    Ok(QueryJson {
        task_name: query.task_name,
        project: query.project.map(|project| ProjectQueryJson {
            text: project.text,
            matches: project
                .matches
                .into_iter()
                .map(|found| ProjectMatchJson {
                    project: found.project.map(|id| id.to_string()),
                    text: found.text,
                })
                .collect(),
        }),
    })
}

/// Reads the project after a `#` out of the text typed to find or create a
/// task. Needs no open bridge.
///
/// The request is JSON: `{"text", "projects": [{"id", "name"}]}`, with the
/// project that wins among equal matches first. The answer is `{"taskName",
/// "project"}`. `project` is null when the text names none, otherwise
/// `{"text", "matches": [{"project", "text"}]}`, best first. A match has the ID
/// of its project, or null for no project, and the text that picks it for the
/// same task. An empty `text` picks none of them, and empty `matches` mean that
/// it names a new project.
///
/// # Safety
/// `request` must be null or a valid C string. Free the result with
/// `tt_bridge_string_free`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tt_bridge_read_task_query(request: *const c_char) -> *mut c_char {
    // SAFETY: The caller supplies a valid C string or null.
    unsafe { with_request(request, read) }
}

#[cfg(test)]
mod tests {
    use std::ffi::CString;

    use serde_json::{Value, json};

    use super::*;
    use crate::test_support::response;

    const NORTH: &str = "00000000-0000-7000-8000-000000000001";

    fn call(text: &str, id: &str, name: &str) -> Value {
        let request = json!({ "text": text, "projects": [{ "id": id, "name": name }] });
        let request = CString::new(request.to_string()).unwrap();
        // SAFETY: The request is a live C string and the result is released by `response`.
        response(unsafe { tt_bridge_read_task_query(request.as_ptr()) })
    }

    #[test]
    fn the_answer_has_the_task_and_the_matching_projects() {
        for (text, project) in [
            ("code", Value::Null),
            (
                "code #no",
                json!({ "text": "no", "matches": [
                    { "project": NORTH, "text": "code #North" },
                    { "project": null, "text": "code #No project" },
                ] }),
            ),
            ("code #Initech", json!({ "text": "Initech", "matches": [] })),
        ] {
            assert_eq!(
                call(text, NORTH, "North"),
                json!({ "data": { "taskName": "code", "project": project } })
            );
        }
    }

    #[test]
    fn unusable_projects_name_the_problem() {
        assert_eq!(call("", "p1", "North")["error"], "Invalid project ID");
        assert_eq!(
            call("", NORTH, " ")["error"],
            "project name must not be empty"
        );
    }
}
