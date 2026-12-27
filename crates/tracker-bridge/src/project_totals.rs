use std::ffi::c_char;

use jiff::SignedDuration;
use serde::{Deserialize, Serialize};
use tracker_application::project_totals::project_totals;

use crate::failure::BridgeError;
use crate::ffi::{parse, with_request};

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct TotalsRequest {
    tasks: Vec<TaskRequest>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct TaskRequest {
    project_id: Option<String>,
    duration_microseconds: i64,
}

#[derive(Serialize)]
struct TotalsJson {
    totals: Vec<TotalJson>,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct TotalJson {
    project_id: Option<String>,
    duration_microseconds: i64,
}

fn totals(request: TotalsRequest) -> Result<TotalsJson, BridgeError> {
    let tasks = request
        .tasks
        .iter()
        .map(|task| {
            let project = task
                .project_id
                .as_deref()
                .map(|id| parse(id, "Invalid project ID"))
                .transpose()?;
            Ok((
                project,
                SignedDuration::from_micros(task.duration_microseconds),
            ))
        })
        .collect::<Result<Vec<_>, BridgeError>>()?;
    let totals = project_totals(tasks)
        .into_iter()
        .map(|total| {
            Ok(TotalJson {
                project_id: total.project.map(|id| id.to_string()),
                duration_microseconds: i64::try_from(total.duration.as_micros())
                    .map_err(|_| BridgeError::from("Project total is out of range".to_owned()))?,
            })
        })
        .collect::<Result<Vec<_>, BridgeError>>()?;
    Ok(TotalsJson { totals })
}

/// Adds up the time of tasks per project, longest first. Needs no open bridge.
///
/// The request is JSON: `{"tasks": [{"projectId", "durationMicroseconds"}]}`,
/// where a null `projectId` is a task without a project. The answer lists each
/// project with time as `{"totals": [{"projectId", "durationMicroseconds"}]}`.
///
/// # Safety
/// `request` must be null or a valid C string. Free the result with
/// `tt_bridge_string_free`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tt_bridge_project_totals(request: *const c_char) -> *mut c_char {
    // SAFETY: The caller supplies a valid C string or null.
    unsafe { with_request(request, totals) }
}

#[cfg(test)]
mod tests {
    use std::ffi::CString;

    use serde_json::{Value, json};

    use super::*;
    use crate::test_support::response;

    const ACME: &str = "00000000-0000-7000-8000-000000000001";

    fn call(request: &Value) -> Value {
        let text = CString::new(request.to_string()).unwrap();
        // SAFETY: The request is a live C string and the result is released by `response`.
        response(unsafe { tt_bridge_project_totals(text.as_ptr()) })
    }

    fn task(project: Value, micros: i64) -> Value {
        json!({ "projectId": project, "durationMicroseconds": micros })
    }

    #[test]
    fn tasks_add_up_per_project_and_without_one() {
        let request = json!({ "tasks": [
            task(json!(ACME), 1_500_000), task(Value::Null, 1), task(json!(ACME), 600_000),
        ]});
        assert_eq!(
            call(&request),
            json!({ "data": { "totals": [task(json!(ACME), 2_100_000), task(Value::Null, 1)] } })
        );
    }

    #[test]
    fn unusable_requests_name_the_problem() {
        for (tasks, message) in [
            (json!([task(json!("p1"), 1)]), "Invalid project ID"),
            (
                json!([task(Value::Null, i64::MAX), task(Value::Null, 1)]),
                "Project total is out of range",
            ),
        ] {
            assert_eq!(call(&json!({ "tasks": tasks }))["error"], json!(message));
        }
    }
}
