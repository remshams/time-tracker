use axum::{Json, routing::get};
use jiff::Timestamp;
use tempfile::TempDir;
use tracker_remote::RemoteApplication;
use tracker_remote::RemoteFailureKind;

use crate::support::{StubServer, connected, healthy_router, name};

fn note_date(raw: &str) -> tracker_domain::NoteDate {
    raw.parse().unwrap()
}

fn note_text(raw: &str) -> tracker_domain::DailyNoteText {
    tracker_domain::DailyNoteText::new(raw).unwrap()
}

#[tokio::test]
async fn daily_notes_round_trip_and_a_stale_save_reports_the_changed_note() {
    use tracker_application::ApplicationFailureCategory;
    use tracker_domain::DailyNote;

    let directory = TempDir::new().unwrap();
    let router =
        tracker_server::router_for_database(&directory.path().join("notes.sqlite3")).unwrap();
    let server = StubServer::from_router(router);
    let at = Timestamp::from_second(1_800_000_000).unwrap();
    let mut client = connected(&server.endpoint()).await.unwrap();
    let mut other = connected(&server.endpoint()).await.unwrap();
    let task = client.create_task(name("Review"), at).await.unwrap();
    let wednesday = note_date("2026-12-02");

    let saved = client
        .save_daily_note(task.id(), wednesday, None, Some(&note_text("Reviewed")), at)
        .await
        .unwrap();
    assert_eq!(
        saved,
        Some(DailyNote::new(task.id(), wednesday, note_text("Reviewed")))
    );
    assert_eq!(
        other.daily_notes(wednesday).await.unwrap(),
        vec![DailyNote::new(task.id(), wednesday, note_text("Reviewed"))]
    );
    other
        .save_daily_note(
            task.id(),
            wednesday,
            Some(&note_text("Reviewed")),
            Some(&note_text("Other window")),
            at,
        )
        .await
        .unwrap();

    let error = client
        .save_daily_note(task.id(), wednesday, Some(&note_text("Reviewed")), None, at)
        .await
        .unwrap_err();
    assert_eq!(
        error.failure().category(),
        ApplicationFailureCategory::DailyNoteChanged
    );
    assert_eq!(
        client
            .save_daily_note(
                task.id(),
                wednesday,
                Some(&note_text("Other window")),
                None,
                at,
            )
            .await
            .unwrap(),
        None
    );
    assert!(client.daily_notes(wednesday).await.unwrap().is_empty());
}

#[tokio::test]
async fn daily_notes_report_an_unavailable_server() {
    let mut client = RemoteApplication::disconnected("http://127.0.0.1:1/").unwrap();
    let error = client
        .daily_notes(note_date("2026-12-02"))
        .await
        .unwrap_err();
    assert_eq!(
        error.failure().source(),
        tracker_application::ApplicationFailureSource::RemoteUnavailable
    );
    assert_eq!(client.last_failure(), Some(RemoteFailureKind::Unavailable));
}

#[tokio::test]
async fn a_note_response_for_another_date_is_a_protocol_failure() {
    let router = healthy_router().route(
        "/v1/daily-notes/{date}",
        get(|| async { Json(serde_json::json!({"date": "2026-12-03", "notes": []})) }),
    );
    let server = StubServer::from_router(router);
    let mut client = RemoteApplication::connect(&server.endpoint())
        .await
        .unwrap();

    let error = client
        .daily_notes(note_date("2026-12-02"))
        .await
        .unwrap_err();

    assert_eq!(
        error.failure().source(),
        tracker_application::ApplicationFailureSource::RemoteProtocol
    );
}
