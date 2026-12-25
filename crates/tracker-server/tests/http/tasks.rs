use axum::http::{Method, StatusCode};
use serde_json::json;
use tempfile::TempDir;
use tracker_protocol::{MutationDto, TaskChangeRequest, WriteGuard};
use uuid::Uuid;

use crate::support::{at, call, create_fixture_task, guard, merge, state, wire};

#[tokio::test]
async fn health_create_retry_and_create_after_another_write() {
    let temp = TempDir::new().unwrap();
    let router = tracker_server::router_for_database(&temp.path().join("tracker.db")).unwrap();
    let (status, health) = call(&router, Method::GET, "/v1/health", None).await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(
        health,
        json!({"status":"ok","protocol_version":tracker_protocol::VERSION})
    );
    let before = state(&router).await;
    assert!(before.0.tasks.is_empty());
    let task_id = Uuid::now_v7().to_string();
    let request = merge(
        json!({"task_id":task_id,"name":"Write tests","occurred_at":wire(at(100))}),
        guard(),
    );
    let (status, first) = call(&router, Method::POST, "/v1/tasks", Some(request.clone())).await;
    assert_eq!(status, StatusCode::OK, "{first}");
    let first: MutationDto = serde_json::from_value(first.clone()).unwrap();
    assert_eq!(state(&router).await.0.tasks.len(), 1);
    let (status, replay) = call(&router, Method::POST, "/v1/tasks", Some(request.clone())).await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(
        replay["result"],
        serde_json::to_value(&first.result).unwrap()
    );
    assert_eq!(replay["replayed"], true);
    let mut different = request.clone();
    different["name"] = json!("Different");
    let (status, error) = call(&router, Method::POST, "/v1/tasks", Some(different)).await;
    assert_eq!(status, StatusCode::CONFLICT);
    assert_eq!(error["code"], "conflict");
    // A create still succeeds after another create changed the catalog.
    let later = merge(
        json!({"task_id":Uuid::now_v7().to_string(),"name":"Later","occurred_at":wire(at(101))}),
        guard(),
    );
    let (status, body) = call(&router, Method::POST, "/v1/tasks", Some(later)).await;
    assert_eq!(status, StatusCode::OK, "{body}");
    let after = state(&router).await;
    assert_eq!(after.0.tasks.len(), 2);
}

#[tokio::test]
async fn task_changes_and_request_limit() {
    let temp = TempDir::new().unwrap();
    let router = tracker_server::router_for_database(&temp.path().join("tracker.db")).unwrap();
    let id = create_fixture_task(&router, "Change this task").await;
    let route = format!("/v1/tasks/{id}");
    let rename = merge(
        json!({"action":"rename","expected_name":"Change this task","name":"Renamed task","occurred_at":wire(at(100))}),
        guard(),
    );
    let (status, body) = call(&router, Method::PATCH, &route, Some(rename)).await;
    assert_eq!(status, StatusCode::OK, "{body}");
    let archive = merge(
        json!({"action":"archive","expected_name":"Renamed task","occurred_at":wire(at(110))}),
        guard(),
    );
    let (status, body) = call(&router, Method::PATCH, &route, Some(archive)).await;
    assert_eq!(status, StatusCode::OK, "{body}");
    assert!(
        state(&router)
            .await
            .0
            .tasks
            .iter()
            .find(|item| item.id == id)
            .unwrap()
            .archived
    );
    let restore = merge(
        json!({"action":"restore","occurred_at":wire(at(120))}),
        guard(),
    );
    let (status, body) = call(&router, Method::PATCH, &route, Some(restore)).await;
    assert_eq!(status, StatusCode::OK, "{body}");
    assert!(
        !state(&router)
            .await
            .0
            .tasks
            .iter()
            .find(|item| item.id == id)
            .unwrap()
            .archived
    );
    let large = json!({"task_id":Uuid::now_v7().to_string(),"name":"x".repeat(17_000),"occurred_at":wire(at(100)),"request_id":Uuid::now_v7().to_string()});
    let (status, _) = call(&router, Method::POST, "/v1/tasks", Some(large)).await;
    assert_eq!(status, StatusCode::PAYLOAD_TOO_LARGE);

    let between_mutated_and_real_limit = json!({
        "task_id": Uuid::now_v7().to_string(),
        "name": "Below the server body limit",
        "occurred_at": wire(at(130)),
        "unexpected": "x".repeat(2_000),
        "request_id": Uuid::now_v7().to_string(),
    });
    let (status, body) = call(
        &router,
        Method::POST,
        "/v1/tasks",
        Some(between_mutated_and_real_limit),
    )
    .await;
    assert_eq!(status, StatusCode::BAD_REQUEST, "{body}");
    assert_eq!(body["code"], "invalid_request");
}

#[tokio::test]
async fn rename_and_archive_reject_a_name_another_client_changed_after_review() {
    let temp = TempDir::new().unwrap();
    let router = tracker_server::router_for_database(&temp.path().join("tracker.db")).unwrap();
    let id = create_fixture_task(&router, "Reviewed task").await;
    let route = format!("/v1/tasks/{id}");
    let other_client = merge(
        json!({"action":"rename","expected_name":"Reviewed task","name":"Other client task","occurred_at":wire(at(100))}),
        guard(),
    );
    let (status, body) = call(&router, Method::PATCH, &route, Some(other_client)).await;
    assert_eq!(status, StatusCode::OK, "{body}");
    let current = state(&router).await;
    // Writes carry no revision, so only the expected name can reject these changes.
    let stale_changes = [
        json!({"action":"rename","expected_name":"Reviewed task","name":"Stale rename","occurred_at":wire(at(110))}),
        json!({"action":"archive","expected_name":"Reviewed task","occurred_at":wire(at(120))}),
    ];
    for change in stale_changes {
        let request = merge(change, guard());
        let (status, body) = call(&router, Method::PATCH, &route, Some(request)).await;
        assert_eq!(status, StatusCode::CONFLICT, "{body}");
        assert_eq!(body["code"], "conflict");
        assert_eq!(state(&router).await, current);
    }
    let task = current.0.tasks.iter().find(|item| item.id == id).unwrap();
    assert_eq!(task.name, "Other client task");
    assert!(!task.archived);
}

#[tokio::test]
async fn rename_and_archive_without_an_expected_name_apply_to_the_current_name() {
    let temp = TempDir::new().unwrap();
    let router = tracker_server::router_for_database(&temp.path().join("tracker.db")).unwrap();
    let id = create_fixture_task(&router, "Reviewed task").await;
    let route = format!("/v1/tasks/{id}");
    let other_client = merge(
        json!({"action":"rename","expected_name":"Reviewed task","name":"Other client task","occurred_at":wire(at(100))}),
        guard(),
    );
    let (status, body) = call(&router, Method::PATCH, &route, Some(other_client)).await;
    assert_eq!(status, StatusCode::OK, "{body}");

    let rename = merge(
        json!({"action":"rename","name":"Unguarded rename","occurred_at":wire(at(110))}),
        guard(),
    );
    let (status, body) = call(&router, Method::PATCH, &route, Some(rename)).await;
    assert_eq!(status, StatusCode::OK, "{body}");
    assert_eq!(body["result"]["value"]["name"], "Unguarded rename");
    assert_eq!(body["result"]["value"]["archived"], false);

    let archive = merge(
        json!({"action":"archive","occurred_at":wire(at(120))}),
        guard(),
    );
    let (status, body) = call(&router, Method::PATCH, &route, Some(archive)).await;
    assert_eq!(status, StatusCode::OK, "{body}");
    assert_eq!(body["result"]["value"]["name"], "Unguarded rename");
    assert_eq!(body["result"]["value"]["archived"], true);
    let tasks = state(&router).await.0.tasks;
    let task = tasks.iter().find(|item| item.id == id).unwrap();
    assert_eq!(task.name, "Unguarded rename");
    assert!(task.archived);
}

#[tokio::test]
async fn rename_and_archive_reject_invalid_names_and_archiving_the_active_task() {
    let temp = TempDir::new().unwrap();
    let router = tracker_server::router_for_database(&temp.path().join("tracker.db")).unwrap();
    let id = create_fixture_task(&router, "Reviewed task").await;
    let route = format!("/v1/tasks/{id}");
    let before = state(&router).await;
    let invalid_changes = [
        json!({"action":"rename","name":"   ","occurred_at":wire(at(100))}),
        json!({"action":"rename","expected_name":"   ","name":"Renamed task","occurred_at":wire(at(100))}),
        json!({"action":"archive","expected_name":"   ","occurred_at":wire(at(100))}),
    ];
    for change in invalid_changes {
        let request = merge(change, guard());
        let (status, body) = call(&router, Method::PATCH, &route, Some(request)).await;
        assert_eq!(status, StatusCode::BAD_REQUEST, "{body}");
        assert_eq!(body["code"], "invalid_request");
        assert_eq!(state(&router).await, before);
    }

    let start = merge(
        json!({"task_id":id,"worklog_id":Uuid::now_v7().to_string(),"expected_active":null,"occurred_at":wire(at(110))}),
        guard(),
    );
    let (status, body) = call(&router, Method::PUT, "/v1/tracking", Some(start)).await;
    assert_eq!(status, StatusCode::OK, "{body}");
    let tracking = state(&router).await;
    let archive = merge(
        json!({"action":"archive","occurred_at":wire(at(120))}),
        guard(),
    );
    let (status, body) = call(&router, Method::PATCH, &route, Some(archive)).await;
    assert_eq!(status, StatusCode::CONFLICT, "{body}");
    assert_eq!(body["code"], "active_task");
    assert_eq!(state(&router).await, tracking);
}

#[test]
fn task_change_requests_send_expected_name_only_when_present() {
    let guard = WriteGuard {
        request_id: "00000000-0000-7000-8000-000000000001".to_owned(),
    };
    let unguarded = TaskChangeRequest::Archive {
        expected_name: None,
        occurred_at: at(100),
        guard: guard.clone(),
    };
    let guarded = TaskChangeRequest::Archive {
        expected_name: Some("Reviewed task".to_owned()),
        occurred_at: at(100),
        guard,
    };

    assert_eq!(
        serde_json::to_string(&unguarded).unwrap(),
        r#"{"action":"archive","occurred_at":"1970-01-01T00:01:40Z","request_id":"00000000-0000-7000-8000-000000000001"}"#
    );
    assert_eq!(
        serde_json::to_string(&guarded).unwrap(),
        r#"{"action":"archive","expected_name":"Reviewed task","occurred_at":"1970-01-01T00:01:40Z","request_id":"00000000-0000-7000-8000-000000000001"}"#
    );
    assert_eq!(
        serde_json::from_str::<TaskChangeRequest>(
            r#"{"action":"rename","name":"Renamed task","occurred_at":"1970-01-01T00:01:40Z","request_id":"00000000-0000-7000-8000-000000000001"}"#
        )
        .unwrap(),
        TaskChangeRequest::Rename {
            expected_name: None,
            name: "Renamed task".to_owned(),
            occurred_at: at(100),
            guard: WriteGuard {
                request_id: "00000000-0000-7000-8000-000000000001".to_owned(),
            },
        }
    );
}

#[tokio::test]
async fn invalid_json_does_not_change_state() {
    let temp = TempDir::new().unwrap();
    let router = tracker_server::router_for_database(&temp.path().join("tracker.db")).unwrap();
    let before = state(&router).await;
    let unknown = merge(
        json!({"task_id":Uuid::now_v7().to_string(),"name":"Input","occurred_at":wire(at(100)),"unexpected":"value"}),
        guard(),
    );
    let (status, body) = call(&router, Method::POST, "/v1/tasks", Some(unknown)).await;
    assert_eq!(status, StatusCode::BAD_REQUEST);
    assert_eq!(body["code"], "invalid_request");
    assert_eq!(state(&router).await, before);
}

#[tokio::test]
async fn error_mapping_distinguishes_invalid_and_missing_tasks() {
    let temp = TempDir::new().unwrap();
    let router = tracker_server::router_for_database(&temp.path().join("tracker.db")).unwrap();
    let before = state(&router).await;

    let invalid_name = merge(
        json!({"task_id":Uuid::now_v7().to_string(),"name":"   ","occurred_at":wire(at(100))}),
        guard(),
    );
    let (status, body) = call(&router, Method::POST, "/v1/tasks", Some(invalid_name)).await;
    assert_eq!(status, StatusCode::BAD_REQUEST);
    assert_eq!(body["code"], "invalid_request");
    assert_eq!(state(&router).await, before);

    let missing_id = Uuid::now_v7().to_string();
    let change = merge(
        json!({"action":"rename","expected_name":"Missing task","name":"Missing task","occurred_at":wire(at(100))}),
        guard(),
    );
    let (status, body) = call(
        &router,
        Method::PATCH,
        &format!("/v1/tasks/{missing_id}"),
        Some(change),
    )
    .await;
    assert_eq!(status, StatusCode::NOT_FOUND);
    assert_eq!(body["code"], "not_found");
    assert_eq!(state(&router).await, before);
}
