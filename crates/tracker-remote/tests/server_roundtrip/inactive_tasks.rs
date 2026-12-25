use jiff::{SignedDuration, Timestamp};
use tracker_remote::RemoteFailureKind;

use crate::support::{TestServer, connected, name, wire};

/// Exercises persisted preview confirmation and verifies the server archives exactly the eligible tasks.
#[tokio::test]
async fn serialized_preview_confirms_the_chosen_period_and_returns_the_persisted_count() {
    let server = TestServer::start();
    let mut client = connected(&server.endpoint()).await.unwrap();
    let as_of = tracker_application::timestamps::canonical_timestamp(Timestamp::now());
    let first = client
        .create_task(
            name("Old planning task"),
            as_of - SignedDuration::from_hours(24 * 10),
        )
        .await
        .unwrap();
    let second = client
        .create_task(
            name("Old review task"),
            as_of - SignedDuration::from_hours(24 * 8),
        )
        .await
        .unwrap();
    let recent = client
        .create_task(
            name("Recent task"),
            as_of - SignedDuration::from_hours(24 * 2),
        )
        .await
        .unwrap();
    let preview = client
        .preview_inactive_tasks_with_period(
            as_of,
            tracker_domain::InactivityPeriod::new(7).unwrap(),
        )
        .await
        .unwrap();
    assert_eq!(preview.as_of(), as_of);
    assert_eq!(preview.inactive_days(), 7);
    assert_eq!(preview.count(), 2);
    let mut expected = vec![first.id().to_string(), second.id().to_string()];
    expected.sort();
    let token = serde_json::to_value(&preview).unwrap();
    let mut candidate_ids: Vec<String> =
        serde_json::from_value(token["candidate_task_ids"].clone()).unwrap();
    candidate_ids.sort();
    assert_eq!(candidate_ids, expected);
    assert!(token.get("revision").is_none());
    let serialized = serde_json::to_string(&preview).unwrap();
    let restored = serde_json::from_str(&serialized).unwrap();
    let count = client.archive_inactive_tasks(&restored).await.unwrap();
    assert_eq!(count, 2);
    client.refresh_task_list().await.unwrap();
    assert!(client.task(first.id()).unwrap().is_archived());
    assert!(client.task(second.id()).unwrap().is_archived());
    assert!(!client.task(recent.id()).unwrap().is_archived());
}

/// Confirms an older preview after other clients' writes and archives the tasks eligible at run time.
#[tokio::test]
async fn remote_inactive_archive_applies_the_preview_period_when_the_command_runs() {
    let server = TestServer::start();
    let mut client = connected(&server.endpoint()).await.unwrap();
    let mut other = connected(&server.endpoint()).await.unwrap();
    let as_of = Timestamp::now();
    let reviewed = client
        .create_task(
            name("Old remote task"),
            as_of - SignedDuration::from_hours(24 * 20),
        )
        .await
        .unwrap();

    let preview = client
        .preview_inactive_tasks_with_period(as_of, tracker_domain::InactivityPeriod::default())
        .await
        .unwrap();
    assert_eq!(preview.count(), 1);
    assert_eq!(
        client.resolve_preview_tasks(&preview).await.unwrap()[0]
            .name()
            .as_str(),
        "Old remote task"
    );
    let recent = other
        .create_task(name("New remote task"), as_of)
        .await
        .unwrap();
    let unreviewed = other
        .create_task(
            name("Unreviewed old task"),
            as_of - SignedDuration::from_hours(24 * 30),
        )
        .await
        .unwrap();

    assert_eq!(client.archive_inactive_tasks(&preview).await.unwrap(), 2);
    assert!(client.last_write_attempted());
    assert!(client.task(reviewed.id()).unwrap().is_archived());
    assert!(client.task(unreviewed.id()).unwrap().is_archived());
    assert!(!client.task(recent.id()).unwrap().is_archived());
}

/// Another client's writes between the preview and the task-list read show in the resolved
/// candidates and never invalidate the preview.
#[tokio::test]
async fn preview_candidates_resolve_after_another_client_writes() {
    let server = TestServer::start();
    let mut client = connected(&server.endpoint()).await.unwrap();
    let as_of = Timestamp::now();
    let candidate = client
        .create_task(
            name("Old task"),
            as_of - SignedDuration::from_hours(24 * 20),
        )
        .await
        .unwrap();
    let preview = client
        .preview_inactive_tasks_with_period(as_of, tracker_domain::InactivityPeriod::default())
        .await
        .unwrap();
    let mut other = connected(&server.endpoint()).await.unwrap();
    other
        .create_task(name("Intervening write"), as_of)
        .await
        .unwrap();
    other
        .rename_task(candidate.id(), name("Renamed old task"), as_of)
        .await
        .unwrap();

    let resolved = client.resolve_preview_tasks(&preview).await.unwrap();
    assert_eq!(resolved.len(), 1);
    assert_eq!(resolved[0].id(), candidate.id());
    assert_eq!(resolved[0].name().as_str(), "Renamed old task");
    assert_eq!(client.last_failure(), None);

    other.archive_task(candidate.id(), as_of).await.unwrap();
    let resolved = client.resolve_preview_tasks(&preview).await.unwrap();
    assert_eq!(resolved.len(), 1);
    assert_eq!(resolved[0].id(), candidate.id());
    assert!(resolved[0].is_archived());
    assert_eq!(client.last_failure(), None);
}

#[tokio::test]
async fn a_preview_candidate_missing_from_the_task_list_is_a_protocol_failure() {
    let server = TestServer::start();
    let mut client = connected(&server.endpoint()).await.unwrap();
    let at = Timestamp::from_second(1_800_000_000).unwrap();
    let known = client.create_task(name("Old task"), at).await.unwrap();
    let preview: tracker_remote::InactiveTaskPreview = serde_json::from_value(serde_json::json!({
        "as_of": wire(at),
        "inactive_days": 14,
        "count": 2,
        "candidate_task_ids": [
            known.id().to_string(),
            tracker_domain::TaskId::generate().to_string(),
        ],
    }))
    .unwrap();

    let error = client.resolve_preview_tasks(&preview).await.unwrap_err();

    assert!(matches!(
        error,
        tracker_application::ApplicationError::RemoteProtocol(message)
            if message == "invalid server response: preview candidate is not in the task list"
    ));
    assert_eq!(client.last_failure(), Some(RemoteFailureKind::Protocol));
}
