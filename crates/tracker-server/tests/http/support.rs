use axum::body::{Body, to_bytes};
use axum::http::{Method, Request, StatusCode};
use jiff::Timestamp;
use serde_json::{Value, json};
use tower::ServiceExt;
use tracker_protocol::{MutationDto, TaskListStateDto, TrackingDto};
use uuid::Uuid;

pub(crate) fn at(seconds: i64) -> Timestamp {
    Timestamp::from_second(seconds).unwrap()
}

/// Exercises handlers in process and decodes JSON errors as well as resource responses.
pub(crate) async fn call(
    router: &axum::Router,
    method: Method,
    uri: &str,
    body: Option<Value>,
) -> (StatusCode, Value) {
    let request = Request::builder()
        .method(method)
        .uri(uri)
        .header("content-type", "application/json")
        .body(Body::from(
            body.map_or_else(String::new, |value| value.to_string()),
        ))
        .unwrap();
    let response = router.clone().oneshot(request).await.unwrap();
    let status = response.status();
    let bytes = to_bytes(response.into_body(), 64 * 1024).await.unwrap();
    let body = serde_json::from_slice(&bytes)
        .unwrap_or_else(|_| json!(String::from_utf8_lossy(&bytes).to_string()));
    (status, body)
}

pub(crate) fn guard() -> Value {
    json!({"request_id":Uuid::now_v7().to_string()})
}

pub(crate) fn merge(mut body: Value, guard: Value) -> Value {
    body.as_object_mut()
        .unwrap()
        .extend(guard.as_object().unwrap().clone());
    body
}

pub(crate) async fn state(router: &axum::Router) -> (TaskListStateDto, TrackingDto) {
    let (status, body) = call(router, Method::GET, "/v1/tasks", None).await;
    assert_eq!(status, StatusCode::OK);
    let tasks: TaskListStateDto = serde_json::from_value(body).unwrap();
    let (status, body) = call(router, Method::GET, "/v1/tracking", None).await;
    assert_eq!(status, StatusCode::OK);
    let tracking: TrackingDto = serde_json::from_value(body).unwrap();
    (tasks, tracking)
}

pub(crate) async fn create_fixture_task(router: &axum::Router, name: &str) -> String {
    let id = Uuid::now_v7().to_string();
    let request = merge(
        json!({"task_id": id, "name": name, "occurred_at": wire(at(0))}),
        guard(),
    );
    let (status, body) = call(router, Method::POST, "/v1/tasks", Some(request)).await;
    assert_eq!(status, StatusCode::OK, "{body}");
    id
}

pub(crate) fn preview_uri(as_of: Timestamp, inactive_days: u32) -> String {
    format!(
        "/v1/tasks/inactive-preview?as_of={}&inactive_days={inactive_days}",
        whole_seconds_text(as_of)
    )
}

/// Reads one worklog from the global history, or `None` when it is absent.
pub(crate) async fn history_worklog(router: &axum::Router, id: &str) -> Option<Value> {
    let (status, history) = call(router, Method::GET, "/v1/worklogs", None).await;
    assert_eq!(status, StatusCode::OK, "{history}");
    history["worklogs"]
        .as_array()
        .unwrap()
        .iter()
        .find(|worklog| worklog["id"] == id)
        .cloned()
}

pub(crate) fn assert_keys(value: &Value, expected: &[&str]) {
    let mut actual: Vec<_> = value
        .as_object()
        .unwrap()
        .keys()
        .map(String::as_str)
        .collect();
    actual.sort_unstable();
    let mut expected = expected.to_vec();
    expected.sort_unstable();
    assert_eq!(actual, expected);
}

/// Sends a write that must succeed and returns its receipt.
pub(crate) async fn write(
    router: &axum::Router,
    method: Method,
    uri: &str,
    body: Value,
) -> MutationDto {
    let (status, response) = call(router, method, uri, Some(merge(body, guard()))).await;
    assert_eq!(status, StatusCode::OK, "{uri}: {response}");
    serde_json::from_value(response).unwrap()
}

/// Starts and stops one worklog so it becomes a completed worklog.
pub(crate) async fn completed_worklog(
    router: &axum::Router,
    task_id: &str,
    start: i64,
    end: i64,
) -> String {
    let worklog_id = Uuid::now_v7().to_string();
    let start = json!({"task_id":task_id,"worklog_id":worklog_id,"expected_active":null,"occurred_at":wire(at(start))});
    write(router, Method::PUT, "/v1/tracking", start).await;
    let stop = json!({"task_id":null,"worklog_id":null,"expected_active":worklog_id,"occurred_at":wire(at(end))});
    write(router, Method::PUT, "/v1/tracking", stop).await;
    worklog_id
}

pub(crate) fn whole_seconds_text(at: Timestamp) -> String {
    tracker_protocol::timestamp::format(Timestamp::from_second(at.as_second()).unwrap())
}

pub(crate) fn wire(at: Timestamp) -> Value {
    json!(tracker_protocol::timestamp::format(at))
}
