use axum::{Json, Router, routing::get};
use jiff::{SignedDuration, Timestamp};
use tracker_application::TaskOrdering;
use tracker_protocol::{HealthDto, VERSION};
use tracker_remote::RemoteApplication;
use tracker_remote::RemoteFailureKind;

use crate::support::{StubServer, TestServer, connected, healthy_router, name, task_items};

#[tokio::test]
async fn remote_client_rejects_each_invalid_health_field_before_adopting_resources() {
    for (health, message) in [
        (
            HealthDto {
                status: "ok".into(),
                protocol_version: VERSION - 1,
            },
            format!(
                "Server uses protocol {}, this app uses {VERSION}",
                VERSION - 1
            ),
        ),
        (
            HealthDto {
                status: "ok".into(),
                protocol_version: VERSION + 1,
            },
            format!(
                "Server uses protocol {}, this app uses {VERSION}",
                VERSION + 1
            ),
        ),
        (
            HealthDto {
                status: "maintenance".into(),
                protocol_version: VERSION,
            },
            "Server reports that it isn't healthy".to_owned(),
        ),
    ] {
        let server = StubServer::with_health(health);
        let mut client = RemoteApplication::disconnected(&server.endpoint()).unwrap();
        let error = client.refresh_task_list().await.unwrap_err();
        assert!(matches!(
            error,
            tracker_remote::RemoteError::IncompatibleServer(_)
        ));
        assert_eq!(error.to_string(), message);
        assert_eq!(client.last_failure(), Some(RemoteFailureKind::Protocol));
        assert!(task_items(&client).is_empty());
    }
}

#[tokio::test]
async fn prewrite_compatibility_failure_does_not_retry_or_recover_resources() {
    use axum::{http::StatusCode, response::IntoResponse};
    use std::sync::{
        Arc,
        atomic::{AtomicUsize, Ordering},
    };
    use tracker_protocol::{InactiveTaskPreviewDto, TaskListStateDto};

    for unavailable in [false, true] {
        let health_reads = Arc::new(AtomicUsize::new(0));
        let resource_reads = Arc::new(AtomicUsize::new(0));
        let health_counter = health_reads.clone();
        let resource_counter = resource_reads.clone();
        let server = StubServer::from_router(
            Router::new()
                .route(
                    "/v1/health",
                    get(move || {
                        let first = health_counter.fetch_add(1, Ordering::SeqCst) == 0;
                        async move {
                            if first && unavailable {
                                return StatusCode::SERVICE_UNAVAILABLE.into_response();
                            }
                            Json(HealthDto {
                                status: "ok".into(),
                                protocol_version: if first { VERSION + 1 } else { VERSION },
                            })
                            .into_response()
                        }
                    }),
                )
                .route(
                    "/v1/tasks",
                    get(move || {
                        resource_counter.fetch_add(1, Ordering::SeqCst);
                        async {
                            Json(TaskListStateDto {
                                tasks: vec![],
                                active_worklog: None,
                                projects: vec![],
                            })
                        }
                    }),
                ),
        );
        let mut client = RemoteApplication::disconnected(&server.endpoint()).unwrap();
        let preview = InactiveTaskPreviewDto {
            as_of: Timestamp::UNIX_EPOCH,
            inactive_days: 7,
            count: 0,
            candidate_task_ids: vec![],
        };
        let preview = serde_json::from_value(serde_json::to_value(preview).unwrap()).unwrap();
        let error = client.archive_inactive_tasks(&preview).await.unwrap_err();
        assert_eq!(health_reads.load(Ordering::SeqCst), 1);
        assert_eq!(resource_reads.load(Ordering::SeqCst), 0);
        assert!(!client.last_write_attempted());
        assert!(client.task_observation().is_none());
        assert!(client.tracking_observation().is_none());
        assert!(!error.failure().recovery_failed());
        assert_eq!(
            error.failure().message(),
            if unavailable {
                "Tracker server is unavailable".to_owned()
            } else {
                format!(
                    "Server uses protocol {}, this app uses {VERSION}",
                    VERSION + 1
                )
            }
        );
        assert_eq!(
            client.last_failure(),
            Some(if unavailable {
                RemoteFailureKind::Unavailable
            } else {
                RemoteFailureKind::Protocol
            })
        );
    }
}

#[tokio::test]
async fn disconnected_client_keeps_last_confirmed_state_and_rejects_writes() {
    let server = TestServer::start();
    let mut client = connected(&server.endpoint()).await.unwrap();
    let at = Timestamp::from_second(1_800_000_000).unwrap();
    client
        .create_task(name("Confirmed task"), at)
        .await
        .unwrap();
    let count = client.tasks(TaskOrdering::RecentlyCreated).len();
    assert_eq!(count, 1);
    drop(server);

    let error = client.refresh_task_list().await.unwrap_err();
    assert!(error.is_unavailable());
    assert_eq!(client.last_failure(), Some(RemoteFailureKind::Unavailable));
    assert_eq!(client.tasks(TaskOrdering::RecentlyCreated).len(), count);
    assert!(client.create_task(name("Offline task"), at).await.is_err());
    assert_eq!(client.tasks(TaskOrdering::RecentlyCreated).len(), count);
    let failure = client
        .task_totals(at, at + SignedDuration::from_secs(1), at)
        .await
        .unwrap_err()
        .failure();
    assert_eq!(
        failure.source(),
        tracker_application::ApplicationFailureSource::RemoteUnavailable
    );
    assert_eq!(failure.message(), "Tracker server is unavailable");
    assert!(!failure.recovery_failed());
}

#[tokio::test]
async fn connection_checks_health_without_initializing_resources() {
    let server = StubServer::from_router(healthy_router());
    let client = RemoteApplication::connect(&server.endpoint())
        .await
        .unwrap();
    assert!(task_items(&client).is_empty());
    assert!(client.task_observation().is_none());
    assert!(client.tracking_observation().is_none());
    assert_eq!(client.last_failure(), None);
    assert!(!client.last_write_attempted());
}

/// A write to a server that stopped after connecting fails before delivery, so its failure is certain.
#[tokio::test]
async fn writes_refused_by_a_stopped_server_are_not_attempted() {
    let mut server = TestServer::start();
    let mut client = connected(&server.endpoint()).await.unwrap();
    let at = Timestamp::from_second(1_800_000_000).unwrap();
    let task = client.create_task(name("Offline task"), at).await.unwrap();
    assert!(client.last_write_attempted());
    server.stop();

    let renamed = client
        .rename_task(
            task.id(),
            name("Offline rename"),
            at + SignedDuration::from_secs(1),
        )
        .await
        .unwrap_err();
    assert_eq!(
        renamed.failure().source(),
        tracker_application::ApplicationFailureSource::RemoteUnavailable
    );
    assert!(!client.last_write_attempted());
    let started = client
        .set_active_task(task.id(), at + SignedDuration::from_secs(2))
        .await
        .unwrap_err();
    assert_eq!(
        started.failure().source(),
        tracker_application::ApplicationFailureSource::RemoteUnavailable
    );
    assert!(!client.last_write_attempted());
    assert_eq!(client.last_failure(), Some(RemoteFailureKind::Unavailable));
    assert_eq!(
        client.task(task.id()).unwrap().name().as_str(),
        "Offline task"
    );
}
