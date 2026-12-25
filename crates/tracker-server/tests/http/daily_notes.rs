use axum::http::{Method, StatusCode};
use serde_json::{Value, json};
use tempfile::TempDir;
use tracker_protocol::{MutationDto, MutationResultDto};
use uuid::Uuid;

use crate::support::{at, call, create_fixture_task, guard, merge, wire, write};

async fn daily_notes(router: &axum::Router, date: &str) -> Value {
    let (status, body) = call(
        router,
        Method::GET,
        &format!("/v1/daily-notes/{date}"),
        None,
    )
    .await;
    assert_eq!(status, StatusCode::OK, "{body}");
    body
}

fn save_note(expected: Option<&str>, text: &str) -> Value {
    let mut body = json!({"text": text, "occurred_at": wire(at(1_000))});
    if let Some(expected) = expected {
        body["expected_text"] = json!(expected);
    }
    body
}

#[tokio::test]
async fn daily_notes_are_saved_read_back_per_date_and_replayed() {
    let temp = TempDir::new().unwrap();
    let router = tracker_server::router_for_database(&temp.path().join("tracker.db")).unwrap();
    let task = create_fixture_task(&router, "Review").await;
    let route = format!("/v1/daily-notes/2026-12-02/{task}");
    let request = merge(
        save_note(None, "  Reviewed the PR\r\nLeft comments  "),
        guard(),
    );

    let (status, body) = call(&router, Method::PUT, &route, Some(request.clone())).await;
    assert_eq!(status, StatusCode::OK, "{body}");
    let receipt: MutationDto = serde_json::from_value(body).unwrap();
    assert_eq!(
        receipt.result,
        MutationResultDto::DailyNote {
            task_id: task.clone(),
            date: "2026-12-02".to_owned(),
            text: Some("Reviewed the PR\nLeft comments".to_owned()),
        }
    );
    let (status, body) = call(&router, Method::PUT, &route, Some(request)).await;
    assert_eq!(status, StatusCode::OK, "{body}");
    let replay: MutationDto = serde_json::from_value(body).unwrap();
    assert!(replay.replayed);
    assert_eq!(replay.result, receipt.result);

    assert_eq!(
        daily_notes(&router, "2026-12-02").await,
        json!({
            "date": "2026-12-02",
            "notes": [{"task_id": task, "text": "Reviewed the PR\nLeft comments"}],
        })
    );
    assert_eq!(
        daily_notes(&router, "2026-12-03").await,
        json!({"date": "2026-12-03", "notes": []})
    );
}

#[tokio::test]
async fn empty_text_deletes_a_reviewed_daily_note() {
    let temp = TempDir::new().unwrap();
    let router = tracker_server::router_for_database(&temp.path().join("tracker.db")).unwrap();
    let task = create_fixture_task(&router, "Review").await;
    let route = format!("/v1/daily-notes/2026-12-02/{task}");
    write(&router, Method::PUT, &route, save_note(None, "Reviewed")).await;

    let receipt = write(
        &router,
        Method::PUT,
        &route,
        save_note(Some("Reviewed"), " "),
    )
    .await;

    assert_eq!(
        receipt.result,
        MutationResultDto::DailyNote {
            task_id: task,
            date: "2026-12-02".to_owned(),
            text: None,
        }
    );
    assert_eq!(daily_notes(&router, "2026-12-02").await["notes"], json!([]));
}

#[tokio::test]
async fn a_daily_note_another_client_changed_is_rejected_without_writing() {
    let temp = TempDir::new().unwrap();
    let router = tracker_server::router_for_database(&temp.path().join("tracker.db")).unwrap();
    let task = create_fixture_task(&router, "Review").await;
    let route = format!("/v1/daily-notes/2026-12-02/{task}");
    write(
        &router,
        Method::PUT,
        &route,
        save_note(None, "Other window"),
    )
    .await;

    for expected in [None, Some("What I saw"), Some("")] {
        let (status, body) = call(
            &router,
            Method::PUT,
            &route,
            Some(merge(save_note(expected, "Mine"), guard())),
        )
        .await;
        assert_eq!(status, StatusCode::CONFLICT, "{body}");
        assert_eq!(
            body,
            json!({"code": "daily_note_changed", "message": "Daily note changed in another client"})
        );
    }
    assert_eq!(
        daily_notes(&router, "2026-12-02").await["notes"][0]["text"],
        "Other window"
    );
}

#[tokio::test]
async fn daily_note_routes_reject_invalid_dates_ids_text_and_unknown_tasks() {
    let temp = TempDir::new().unwrap();
    let router = tracker_server::router_for_database(&temp.path().join("tracker.db")).unwrap();
    let task = create_fixture_task(&router, "Review").await;
    let too_long = "x".repeat(2001);
    let cases = [
        (
            format!("/v1/daily-notes/2026-12-2/{task}"),
            save_note(None, "x"),
            StatusCode::BAD_REQUEST,
            "invalid_request",
        ),
        (
            "/v1/daily-notes/2026-12-02/not-a-task".to_owned(),
            save_note(None, "x"),
            StatusCode::BAD_REQUEST,
            "invalid_request",
        ),
        (
            format!("/v1/daily-notes/2026-12-02/{task}"),
            save_note(None, &too_long),
            StatusCode::BAD_REQUEST,
            "invalid_request",
        ),
        (
            format!("/v1/daily-notes/2026-12-02/{task}"),
            save_note(None, "a\u{1b}b"),
            StatusCode::BAD_REQUEST,
            "invalid_request",
        ),
        (
            format!("/v1/daily-notes/2026-12-02/{task}"),
            save_note(Some(&too_long), "x"),
            StatusCode::BAD_REQUEST,
            "invalid_request",
        ),
        (
            format!("/v1/daily-notes/2026-12-02/{}", Uuid::now_v7()),
            save_note(None, "x"),
            StatusCode::NOT_FOUND,
            "not_found",
        ),
    ];
    for (route, body, status, code) in cases {
        let (actual, response) =
            call(&router, Method::PUT, &route, Some(merge(body, guard()))).await;
        assert_eq!(actual, status, "{route}: {response}");
        assert_eq!(response["code"], code, "{route}");
    }
    let (status, body) = call(&router, Method::GET, "/v1/daily-notes/02.12.2026", None).await;
    assert_eq!(status, StatusCode::BAD_REQUEST, "{body}");
    assert_eq!(
        body["message"],
        "note date must be a calendar date in the form YYYY-MM-DD"
    );
    assert_eq!(daily_notes(&router, "2026-12-02").await["notes"], json!([]));
}
