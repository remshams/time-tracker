use axum::http::{Method, StatusCode};
use jiff::Timestamp;
use serde_json::{Value, json};
use tempfile::TempDir;
use tracker_protocol::{
    InactiveTaskPreviewDto, MutationDto, MutationResultDto, TaskListStateDto, TrackingDto,
};
use uuid::Uuid;

use crate::support::{
    assert_keys, at, call, completed_worklog, create_fixture_task, guard, history_worklog, merge,
    preview_uri, state, wire, write,
};

#[tokio::test]
async fn concurrent_unrelated_commands_both_apply_and_a_duplicate_server_is_rejected() {
    let temp = TempDir::new().unwrap();
    let path = temp.path().join("tracker.db");
    let router = tracker_server::router_for_database(&path).unwrap();
    assert!(tracker_server::router_for_database(&path).is_err());
    let first = merge(
        json!({"task_id":Uuid::now_v7().to_string(),"name":"First","occurred_at":wire(at(100))}),
        guard(),
    );
    let second = merge(
        json!({"task_id":Uuid::now_v7().to_string(),"name":"Second","occurred_at":wire(at(100))}),
        guard(),
    );
    let (left, right) = tokio::join!(
        call(&router, Method::POST, "/v1/tasks", Some(first)),
        call(&router, Method::POST, "/v1/tasks", Some(second))
    );
    assert_eq!(left.0, StatusCode::OK, "{}", left.1);
    assert_eq!(right.0, StatusCode::OK, "{}", right.1);
    assert_eq!(state(&router).await.0.tasks.len(), 2);
}

#[tokio::test]
async fn write_receipts_replay_original_resources_after_subsequent_writes_and_expire_on_restart() {
    let directory = TempDir::new().unwrap();
    let database = directory.path().join("receipts.db");
    let router = tracker_server::router_for_database(&database).unwrap();
    let task_id = Uuid::now_v7().to_string();
    let request = merge(
        json!({"task_id":task_id,"name":"Original project","occurred_at":wire(at(100))}),
        guard(),
    );
    let (status, receipt) = call(&router, Method::POST, "/v1/tasks", Some(request.clone())).await;
    assert_eq!(status, StatusCode::OK);
    assert_keys(&receipt, &["request_id", "replayed", "result"]);
    assert_eq!(receipt["request_id"], request["request_id"]);
    assert_eq!(receipt["replayed"], false);
    let rename = merge(
        json!({"action":"rename","expected_name":"Original project","name":"New project","occurred_at":wire(at(200))}),
        guard(),
    );
    let (status, renamed) = call(
        &router,
        Method::PATCH,
        &format!("/v1/tasks/{task_id}"),
        Some(rename),
    )
    .await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(renamed["result"]["value"]["name"], "New project");
    let (status, replay) = call(&router, Method::POST, "/v1/tasks", Some(request.clone())).await;
    assert_eq!(status, StatusCode::OK);
    assert_keys(&replay, &["request_id", "replayed", "result"]);
    assert_eq!(replay["request_id"], receipt["request_id"]);
    assert_eq!(replay["result"], receipt["result"]);
    assert_eq!(replay["result"]["value"]["name"], "Original project");
    assert_eq!(replay["replayed"], true);
    assert_eq!(state(&router).await.0.tasks[0].name, "New project");
    drop(router);
    let router = tracker_server::router_for_database(&database).unwrap();
    let restarted = state(&router).await;
    // Without its receipt, the retry runs as a new create and finds the existing task.
    let (status, error) = call(&router, Method::POST, "/v1/tasks", Some(request)).await;
    assert_eq!(status, StatusCode::BAD_REQUEST, "{error}");
    assert_eq!(error["code"], "invalid_request");
    assert!(error.get("replayed").is_none());
    assert_eq!(state(&router).await, restarted);
    assert_eq!(restarted.0.tasks.len(), 1);
    assert_eq!(restarted.0.tasks[0].name, "New project");
    let mut invalid_request = merge(
        json!({"task_id":Uuid::now_v7().to_string(),"name":"Invalid receipt","occurred_at":wire(at(100))}),
        guard(),
    );
    invalid_request["request_id"] = json!("invalid-request-id");
    let (status, error) = call(&router, Method::POST, "/v1/tasks", Some(invalid_request)).await;
    assert_eq!(status, StatusCode::BAD_REQUEST);
    assert_eq!(error["code"], "invalid_request");
}

/// Builds a write from a read, lets another client change an unrelated task, then sends the write.
async fn write_after_unrelated_write(
    router: &axum::Router,
    method: Method,
    uri: &str,
    body: impl FnOnce(&(TaskListStateDto, TrackingDto)) -> Value,
) -> MutationDto {
    let read = state(router).await;
    let request = body(&read);
    let other_client = json!({
        "task_id": Uuid::now_v7().to_string(),
        "name": format!("Other client task {}", read.0.tasks.len()),
        "occurred_at": wire(at(0)),
    });
    write(router, Method::POST, "/v1/tasks", other_client).await;
    assert_eq!(state(router).await.0.tasks.len(), read.0.tasks.len() + 1);
    write(router, method, uri, request).await
}

fn task_name_in(read: &(TaskListStateDto, TrackingDto), id: &str) -> String {
    read.0
        .tasks
        .iter()
        .find(|task| task.id == id)
        .unwrap()
        .name
        .clone()
}

fn active_worklog_in(read: &(TaskListStateDto, TrackingDto)) -> Option<String> {
    read.1
        .active_worklog
        .as_ref()
        .map(|worklog| worklog.id.clone())
}

#[tokio::test]
async fn every_write_succeeds_after_an_unrelated_write_by_another_client() {
    let temp = TempDir::new().unwrap();
    let router = tracker_server::router_for_database(&temp.path().join("tracker.db")).unwrap();
    let other = create_fixture_task(&router, "Other task").await;
    let id = Uuid::now_v7().to_string();
    let task_route = format!("/v1/tasks/{id}");
    let worklog_id = Uuid::now_v7().to_string();
    let worklog_route = format!("/v1/worklogs/{worklog_id}");

    let created = write_after_unrelated_write(
        &router,
        Method::POST,
        "/v1/tasks",
        |_| json!({"task_id":id,"name":"Reviewed task","occurred_at":wire(at(100))}),
    )
    .await;
    assert!(
        matches!(created.result, MutationResultDto::Task(task) if task.name == "Reviewed task")
    );
    let renamed = write_after_unrelated_write(&router, Method::PATCH, &task_route, |read| {
        json!({"action":"rename","expected_name":task_name_in(read, &id),"name":"Renamed task","occurred_at":wire(at(110))})
    })
    .await;
    assert!(matches!(renamed.result, MutationResultDto::Task(task) if task.name == "Renamed task"));
    let archived = write_after_unrelated_write(&router, Method::PATCH, &task_route, |read| {
        json!({"action":"archive","expected_name":task_name_in(read, &id),"occurred_at":wire(at(120))})
    })
    .await;
    assert!(matches!(archived.result, MutationResultDto::Task(task) if task.archived));
    let restored = write_after_unrelated_write(
        &router,
        Method::PATCH,
        &task_route,
        |_| json!({"action":"restore","occurred_at":wire(at(130))}),
    )
    .await;
    assert!(matches!(restored.result, MutationResultDto::Task(task) if !task.archived));

    let started = write_after_unrelated_write(&router, Method::PUT, "/v1/tracking", |read| {
        json!({"task_id":id,"worklog_id":worklog_id,"expected_active":active_worklog_in(read),"occurred_at":wire(at(200))})
    })
    .await;
    assert!(
        matches!(started.result, MutationResultDto::Worklog(worklog) if worklog.id == worklog_id)
    );
    let switched = write_after_unrelated_write(&router, Method::PUT, "/v1/tracking", |read| {
        json!({"task_id":other,"worklog_id":Uuid::now_v7().to_string(),"expected_active":active_worklog_in(read),"occurred_at":wire(at(300))})
    })
    .await;
    assert!(
        matches!(switched.result, MutationResultDto::TrackingSwitched { stopped, .. } if stopped.id == worklog_id)
    );
    let cleared = write_after_unrelated_write(&router, Method::PUT, "/v1/tracking", |read| {
        json!({"task_id":null,"worklog_id":null,"expected_active":active_worklog_in(read),"occurred_at":wire(at(400))})
    })
    .await;
    assert!(
        matches!(cleared.result, MutationResultDto::Worklog(worklog) if worklog.end == Some(at(400)))
    );

    let corrected = write_after_unrelated_write(&router, Method::PATCH, &worklog_route, |_| {
        json!({"action":"correct","expected_start":wire(at(200)),"expected_end":wire(at(300)),"replacement_start":wire(at(210)),"replacement_end":wire(at(290)),"occurred_at":wire(at(500))})
    })
    .await;
    assert!(
        matches!(corrected.result, MutationResultDto::Worklog(worklog) if worklog.start == at(210))
    );
    let moved = write_after_unrelated_write(&router, Method::PATCH, &worklog_route, |_| {
        json!({"action":"move","expected_task_id":id,"expected_start":wire(at(210)),"expected_end":wire(at(290)),"destination_task_id":other})
    })
    .await;
    assert!(
        matches!(moved.result, MutationResultDto::Worklog(worklog) if worklog.task_id == other)
    );
    let deleted = write_after_unrelated_write(
        &router,
        Method::DELETE,
        &worklog_route,
        |_| json!({"expected_task_id":other,"expected_start":wire(at(210)),"expected_end":wire(at(290))}),
    )
    .await;
    assert!(
        matches!(deleted.result, MutationResultDto::Worklog(worklog) if worklog.id == worklog_id)
    );
    assert_eq!(history_worklog(&router, &worklog_id).await, None);

    let as_of = Timestamp::now();
    let (status, body) = call(&router, Method::GET, &preview_uri(as_of), None).await;
    assert_eq!(status, StatusCode::OK, "{body}");
    let preview: InactiveTaskPreviewDto = serde_json::from_value(body).unwrap();
    let archived_inactive = write_after_unrelated_write(
        &router,
        Method::POST,
        "/v1/tasks/archive-inactive",
        |_| json!({"as_of": wire(preview.as_of), "inactive_days": preview.inactive_days}),
    )
    .await;
    // The other client's latest task also counts because it was created long ago.
    assert_eq!(
        archived_inactive.result,
        MutationResultDto::ArchivedInactive {
            count: preview.count + 1
        }
    );
}

/// Sends each write, expects the given conflict code and checks that nothing changed.
async fn assert_conflicts_without_writing(
    router: &axum::Router,
    cases: Vec<(Method, String, Value, &str)>,
) {
    let before = state(router).await;
    let (_, history) = call(router, Method::GET, "/v1/worklogs", None).await;
    for (method, uri, body, code) in cases {
        let (status, response) = call(router, method, &uri, Some(merge(body, guard()))).await;
        assert_eq!(status, StatusCode::CONFLICT, "{uri}: {response}");
        assert_eq!(response["code"], code, "{uri}: {response}");
        assert_eq!(state(router).await, before);
        assert_eq!(
            call(router, Method::GET, "/v1/worklogs", None).await.1,
            history
        );
    }
}

/// Task names on rename and archive are covered by
/// `rename_and_archive_reject_a_name_another_client_changed_after_review`.
#[tokio::test]
async fn writes_based_on_an_outdated_item_are_rejected_by_expected_values() {
    let temp = TempDir::new().unwrap();
    let router = tracker_server::router_for_database(&temp.path().join("tracker.db")).unwrap();
    let first = create_fixture_task(&router, "First task").await;
    let second = create_fixture_task(&router, "Second task").await;
    // This client reviews the worklog on the first task from 100 to 150.
    let worklog_id = completed_worklog(&router, &first, 100, 150).await;
    let route = format!("/v1/worklogs/{worklog_id}");
    // Another client corrects the times and then moves the worklog.
    write(
        &router,
        Method::PATCH,
        &route,
        json!({"action":"correct","expected_start":wire(at(100)),"expected_end":wire(at(150)),"replacement_start":wire(at(90)),"replacement_end":wire(at(140)),"occurred_at":wire(at(160))}),
    )
    .await;
    write(
        &router,
        Method::PATCH,
        &route,
        json!({"action":"move","expected_task_id":first,"expected_start":wire(at(90)),"expected_end":wire(at(140)),"destination_task_id":second}),
    )
    .await;
    let changed = "worklog_changed";
    assert_conflicts_without_writing(
        &router,
        vec![
            (
                Method::PATCH,
                route.clone(),
                json!({"action":"move","expected_task_id":second,"expected_start":wire(at(100)),"expected_end":wire(at(150)),"destination_task_id":first}),
                changed,
            ),
            (
                Method::PATCH,
                route.clone(),
                json!({"action":"move","expected_task_id":first,"expected_start":wire(at(90)),"expected_end":wire(at(140)),"destination_task_id":first}),
                changed,
            ),
            (
                Method::PATCH,
                route.clone(),
                json!({"action":"correct","expected_start":wire(at(100)),"expected_end":wire(at(150)),"replacement_start":wire(at(95)),"replacement_end":wire(at(145)),"occurred_at":wire(at(170))}),
                changed,
            ),
            (
                Method::DELETE,
                route.clone(),
                json!({"expected_task_id":second,"expected_start":wire(at(100)),"expected_end":wire(at(150))}),
                changed,
            ),
            (
                Method::DELETE,
                route.clone(),
                json!({"expected_task_id":first,"expected_start":wire(at(90)),"expected_end":wire(at(140))}),
                changed,
            ),
        ],
    )
    .await;

    // This client reviews idle tracking before another client starts a timer.
    let reviewed_id = Uuid::now_v7().to_string();
    write(
        &router,
        Method::PUT,
        "/v1/tracking",
        json!({"task_id":second,"worklog_id":reviewed_id,"expected_active":null,"occurred_at":wire(at(200))}),
    )
    .await;
    assert_conflicts_without_writing(
        &router,
        vec![
            (
                Method::PUT,
                "/v1/tracking".to_owned(),
                json!({"task_id":first,"worklog_id":Uuid::now_v7().to_string(),"expected_active":null,"occurred_at":wire(at(210))}),
                "conflict",
            ),
        ],
    )
    .await;

    // This client reviews the timer before another client switches it.
    write(
        &router,
        Method::PUT,
        "/v1/tracking",
        json!({"task_id":first,"worklog_id":Uuid::now_v7().to_string(),"expected_active":reviewed_id,"occurred_at":wire(at(300))}),
    )
    .await;
    assert_conflicts_without_writing(
        &router,
        vec![
            (
                Method::PUT,
                "/v1/tracking".to_owned(),
                json!({"task_id":second,"worklog_id":Uuid::now_v7().to_string(),"expected_active":reviewed_id,"occurred_at":wire(at(310))}),
                "conflict",
            ),
            (
                Method::PUT,
                "/v1/tracking".to_owned(),
                json!({"task_id":null,"worklog_id":null,"expected_active":reviewed_id,"occurred_at":wire(at(310))}),
                "conflict",
            ),
        ],
    )
    .await;
}

/// A protocol 5 client sends `expected_revision`; the server rejects the field instead of
/// ignoring it.
#[tokio::test]
async fn writes_that_send_an_expected_revision_are_rejected_without_writing() {
    let temp = TempDir::new().unwrap();
    let router = tracker_server::router_for_database(&temp.path().join("tracker.db")).unwrap();
    let id = create_fixture_task(&router, "Reviewed task").await;
    let other = create_fixture_task(&router, "Other task").await;
    let worklog_id = completed_worklog(&router, &id, 100, 150).await;
    let task_route = format!("/v1/tasks/{id}");
    let worklog_route = format!("/v1/worklogs/{worklog_id}");
    let before = state(&router).await;
    let (_, history) = call(&router, Method::GET, "/v1/worklogs", None).await;
    let cases = [
        (
            Method::POST,
            "/v1/tasks".to_owned(),
            json!({"task_id":Uuid::now_v7().to_string(),"name":"New task","occurred_at":wire(at(200))}),
        ),
        (
            Method::PATCH,
            task_route.clone(),
            json!({"action":"rename","expected_name":"Reviewed task","name":"Renamed task","occurred_at":wire(at(200))}),
        ),
        (
            Method::PATCH,
            task_route.clone(),
            json!({"action":"archive","expected_name":"Reviewed task","occurred_at":wire(at(200))}),
        ),
        (
            Method::PATCH,
            task_route.clone(),
            json!({"action":"restore","occurred_at":wire(at(200))}),
        ),
        (
            Method::POST,
            "/v1/tasks/archive-inactive".to_owned(),
            json!({"as_of":wire(Timestamp::now()),"inactive_days":7}),
        ),
        (
            Method::PUT,
            "/v1/tracking".to_owned(),
            json!({"task_id":id,"worklog_id":Uuid::now_v7().to_string(),"expected_active":null,"occurred_at":wire(at(200))}),
        ),
        (
            Method::PATCH,
            worklog_route.clone(),
            json!({"action":"correct","expected_start":wire(at(100)),"expected_end":wire(at(150)),"replacement_start":wire(at(90)),"replacement_end":wire(at(140)),"occurred_at":wire(at(200))}),
        ),
        (
            Method::PATCH,
            worklog_route.clone(),
            json!({"action":"move","expected_task_id":id,"expected_start":wire(at(100)),"expected_end":wire(at(150)),"destination_task_id":other}),
        ),
        (
            Method::DELETE,
            worklog_route.clone(),
            json!({"expected_task_id":id,"expected_start":wire(at(100)),"expected_end":wire(at(150))}),
        ),
    ];
    for (method, uri, body) in cases {
        let mut request = merge(body, guard());
        request["expected_revision"] = json!("00000000-0000-7000-8000-000000000000:3");
        let (status, response) = call(&router, method, &uri, Some(request)).await;
        assert_eq!(status, StatusCode::BAD_REQUEST, "{uri}: {response}");
        assert_eq!(response["code"], "invalid_request", "{uri}: {response}");
        assert_eq!(response["message"], "Invalid JSON request", "{uri}");
        assert_eq!(state(&router).await, before);
        assert_eq!(
            call(&router, Method::GET, "/v1/worklogs", None).await.1,
            history
        );
    }
}
