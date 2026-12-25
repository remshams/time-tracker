use axum::http::{Method, StatusCode};
use serde_json::json;
use tempfile::TempDir;
use tracker_protocol::{MutationDto, MutationResultDto};
use uuid::Uuid;

use crate::support::{
    at, call, create_fixture_task, guard, merge, state, whole_seconds_text, wire,
};

#[tokio::test]
async fn tracking_survives_restart_and_worklogs_support_edits() {
    let temp = TempDir::new().unwrap();
    let path = temp.path().join("tracker.db");
    let router = tracker_server::router_for_database(&path).unwrap();
    let first_task = create_fixture_task(&router, "First project").await;
    let second_task = create_fixture_task(&router, "Second project").await;
    let first_id = Uuid::now_v7().to_string();
    let set = merge(
        json!({"task_id":first_task,"worklog_id":first_id,"expected_active":null,"occurred_at":wire(at(100))}),
        guard(),
    );
    let (status, body) = call(&router, Method::PUT, "/v1/tracking", Some(set)).await;
    assert_eq!(status, StatusCode::OK, "{body}");
    let started: MutationDto = serde_json::from_value(body).unwrap();
    assert!(
        matches!(&started.result, MutationResultDto::Worklog(worklog) if worklog.id == first_id)
    );
    assert_eq!(
        state(&router).await.1.active_worklog.as_ref().unwrap().id,
        first_id
    );
    drop(router);

    let router = tracker_server::router_for_database(&path).unwrap();
    let resumed = state(&router).await;
    assert_eq!(resumed.1.active_worklog.as_ref().unwrap().id, first_id);
    let switch_id = Uuid::now_v7().to_string();
    let switch = merge(
        json!({"task_id":second_task,"worklog_id":switch_id,"expected_active":first_id,"occurred_at":wire(at(150))}),
        guard(),
    );
    let (status, body) = call(&router, Method::PUT, "/v1/tracking", Some(switch)).await;
    assert_eq!(status, StatusCode::OK, "{body}");
    assert_eq!(
        state(&router).await.1.active_worklog.as_ref().unwrap().id,
        switch_id
    );
    let clear = merge(
        json!({"task_id":null,"worklog_id":null,"expected_active":switch_id,"occurred_at":wire(at(200))}),
        guard(),
    );
    let (status, body) = call(&router, Method::PUT, "/v1/tracking", Some(clear)).await;
    assert_eq!(status, StatusCode::OK, "{body}");
    assert!(state(&router).await.1.active_worklog.is_none());

    let (status, body) = call(&router, Method::GET, "/v1/worklogs", None).await;
    assert_eq!(status, StatusCode::OK, "{body}");
    assert_eq!(body["worklogs"].as_array().unwrap().len(), 2);
    let route = format!("/v1/worklogs?task_id={first_task}");
    let (status, body) = call(&router, Method::GET, &route, None).await;
    assert_eq!(status, StatusCode::OK, "{body}");
    assert_eq!(body["worklogs"].as_array().unwrap().len(), 1);

    let correction = merge(
        json!({"action":"correct","expected_start":wire(at(100)),"expected_end":wire(at(150)),"replacement_start":wire(at(90)),"replacement_end":wire(at(140)),"occurred_at":wire(at(210))}),
        guard(),
    );
    let route = format!("/v1/worklogs/{first_id}");
    let (status, body) = call(&router, Method::PATCH, &route, Some(correction)).await;
    assert_eq!(status, StatusCode::OK, "{body}");
    let movement = merge(
        json!({"action":"move","expected_task_id":first_task,"expected_start":wire(at(90)),"expected_end":wire(at(140)),"destination_task_id":second_task}),
        guard(),
    );
    let (status, body) = call(&router, Method::PATCH, &route, Some(movement)).await;
    assert_eq!(status, StatusCode::OK, "{body}");
    let report_uri = format!(
        "/v1/reports/task-totals?start={}&end={}&now={}",
        whole_seconds_text(at(0)),
        whole_seconds_text(at(300)),
        whole_seconds_text(at(300))
    );
    let (status, body) = call(&router, Method::GET, &report_uri, None).await;
    assert_eq!(status, StatusCode::OK, "{body}");
    assert_eq!(body["total_us"], 100_000_000);
    let deletion = merge(
        json!({"expected_task_id":second_task,"expected_start":wire(at(90)),"expected_end":wire(at(140))}),
        guard(),
    );
    let (status, body) = call(&router, Method::DELETE, &route, Some(deletion)).await;
    assert_eq!(status, StatusCode::OK, "{body}");
    let deleted: MutationDto = serde_json::from_value(body).unwrap();
    assert!(
        matches!(&deleted.result, MutationResultDto::Worklog(worklog) if worklog.id == first_id && worklog.task_id == second_task)
    );
    assert!(state(&router).await.1.active_worklog.is_none());
    let (status, body) = call(&router, Method::GET, "/v1/worklogs", None).await;
    assert_eq!(status, StatusCode::OK, "{body}");
    assert_eq!(body["worklogs"].as_array().unwrap().len(), 1);
}

#[tokio::test]
async fn stopping_an_already_idle_tracker_is_an_idempotent_success() {
    let temp = TempDir::new().unwrap();
    let router = tracker_server::router_for_database(&temp.path().join("tracker.db")).unwrap();
    let request = merge(
        json!({"task_id":null,"worklog_id":null,"expected_active":Uuid::now_v7().to_string(),"occurred_at":wire(at(100))}),
        guard(),
    );

    let (status, first) = call(&router, Method::PUT, "/v1/tracking", Some(request.clone())).await;
    assert_eq!(status, StatusCode::OK, "{first}");
    assert_eq!(first["result"]["kind"], "tracking_already_idle");
    assert!(state(&router).await.1.active_worklog.is_none());

    let (status, retry) = call(&router, Method::PUT, "/v1/tracking", Some(request)).await;
    assert_eq!(status, StatusCode::OK, "{retry}");
    assert_eq!(retry["result"], first["result"]);
    assert_eq!(retry["replayed"], true);
    assert!(state(&router).await.0.tasks.is_empty());
}

#[tokio::test]
async fn a_tracking_request_without_a_task_or_an_expected_timer_is_invalid() {
    let temp = TempDir::new().unwrap();
    let router = tracker_server::router_for_database(&temp.path().join("tracker.db")).unwrap();
    let request = merge(
        json!({"task_id":null,"worklog_id":null,"expected_active":null,"occurred_at":wire(at(100))}),
        guard(),
    );

    let (status, body) = call(&router, Method::PUT, "/v1/tracking", Some(request)).await;

    assert_eq!(status, StatusCode::BAD_REQUEST, "{body}");
    assert_eq!(body["code"], "invalid_request");
    assert_eq!(body["message"], "Invalid tracking request");
}
