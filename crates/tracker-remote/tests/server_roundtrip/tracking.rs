use axum::{Json, routing::get};
use jiff::{SignedDuration, Timestamp};
use tracker_application::{ClearActiveTaskOutcome, SetActiveTaskOutcome};
use tracker_domain::{WorklogId, WorklogTimes};
use tracker_protocol::TaskListStateDto;
use tracker_remote::RemoteApplication;

use crate::support::{
    StubServer, TestServer, active_worklog, connected, healthy_router, name, task_items,
};

#[tokio::test]
async fn queued_switch_preserves_the_active_worklog_seen_at_click_time() {
    let server = TestServer::start();
    let mut first = connected(&server.endpoint()).await.unwrap();
    let at = Timestamp::from_second(1_800_000_000).unwrap();
    let source = first.create_task(name("Original timer"), at).await.unwrap();
    let destination = first
        .create_task(name("Selected destination"), at)
        .await
        .unwrap();
    let concurrent = first
        .create_task(name("Concurrent timer"), at)
        .await
        .unwrap();
    let reviewed = match first
        .set_active_task(source.id(), at + SignedDuration::from_secs(1))
        .await
        .unwrap()
    {
        SetActiveTaskOutcome::Started { worklog } => worklog.id(),
        _ => panic!("expected start"),
    };
    let mut second = connected(&server.endpoint()).await.unwrap();
    first
        .set_active_task(concurrent.id(), at + SignedDuration::from_secs(2))
        .await
        .unwrap();
    second.refresh_task_list().await.unwrap();
    let error = second
        .set_active_task_with_expected_active(
            destination.id(),
            Some(reviewed),
            at + SignedDuration::from_secs(3),
        )
        .await
        .unwrap_err();
    assert_eq!(
        error.failure().message(),
        "Tracking state changed in another client. Refreshed state."
    );
    assert!(second.last_write_attempted());
    first.refresh_tracking().await.unwrap();
    assert!(
        matches!(first.current_tracking(),tracker_domain::TrackingState::Running {worklog} if worklog.task_id()==concurrent.id())
    );
    let current = active_worklog(&first).as_ref().unwrap().id();
    second
        .set_active_task_with_expected_active(
            destination.id(),
            Some(current),
            at + SignedDuration::from_secs(4),
        )
        .await
        .unwrap();
    first.refresh_tracking().await.unwrap();
    assert!(
        matches!(first.current_tracking(),tracker_domain::TrackingState::Running {worklog} if worklog.task_id()==destination.id())
    );
}

/// Stopping a timer that another client already stopped succeeds as a no-op.
#[tokio::test]
async fn stopping_a_timer_another_client_stopped_reports_already_idle() {
    let server = TestServer::start();
    let mut client = connected(&server.endpoint()).await.unwrap();
    let at = Timestamp::from_second(1_800_000_000).unwrap();
    let task = client.create_task(name("Shared timer"), at).await.unwrap();
    let started = match client
        .set_active_task(task.id(), at + SignedDuration::from_secs(1))
        .await
        .unwrap()
    {
        SetActiveTaskOutcome::Started { worklog } => worklog,
        _ => panic!("expected start"),
    };
    let mut other = connected(&server.endpoint()).await.unwrap();
    other
        .clear_active_task(started.id(), at + SignedDuration::from_secs(2))
        .await
        .unwrap();

    let outcome = client
        .clear_active_task(started.id(), at + SignedDuration::from_secs(3))
        .await
        .unwrap();

    assert!(matches!(outcome, ClearActiveTaskOutcome::AlreadyIdle));
    assert!(client.last_write_attempted());
    assert!(active_worklog(&client).is_none());
}

/// The server rejects stopping a replaced timer, and recovery adopts the new coherent pair.
#[tokio::test]
async fn coherent_stop_of_a_replaced_timer_is_rejected_and_adopts_the_new_pair() {
    let server = TestServer::start();
    let at = Timestamp::from_second(1_800_000_000).unwrap();
    let mut first = connected(&server.endpoint()).await.unwrap();
    let original_task = first
        .create_task(name("Original timer task"), at)
        .await
        .unwrap();
    let original_timer = match first
        .set_active_task(original_task.id(), at + SignedDuration::from_secs(1))
        .await
        .unwrap()
    {
        SetActiveTaskOutcome::Started { worklog } => worklog,
        _ => panic!("expected original timer"),
    };
    let mut second = RemoteApplication::connect(&server.endpoint())
        .await
        .unwrap();
    second.refresh_task_list().await.unwrap();
    let new_task = first
        .create_task(name("New timer task"), at + SignedDuration::from_secs(2))
        .await
        .unwrap();
    first
        .set_active_task(new_task.id(), at + SignedDuration::from_secs(3))
        .await
        .unwrap();

    let error = second
        .clear_active_task(original_timer.id(), at + SignedDuration::from_secs(4))
        .await
        .unwrap_err();
    assert_eq!(
        error.failure().category(),
        tracker_application::ApplicationFailureCategory::General
    );
    assert_eq!(
        error.failure().message(),
        "Tracking state changed in another client. Refreshed state."
    );
    assert!(second.last_write_attempted());
    assert_eq!(
        active_worklog(&second).as_ref().unwrap().task_id(),
        new_task.id()
    );
    assert!(
        task_items(&second)
            .iter()
            .any(|item| item.task.id() == new_task.id())
    );
}

/// A fresh coherent client sends its command; the server rejects the unreviewed timer and recovery adopts a pair.
#[tokio::test]
async fn coherent_rejected_tracking_command_initializes_a_pair_during_recovery() {
    let server = TestServer::start();
    let at = Timestamp::from_second(1_800_000_000).unwrap();
    let mut first = connected(&server.endpoint()).await.unwrap();
    let running_task = first.create_task(name("Running task"), at).await.unwrap();
    let target = first.create_task(name("Target task"), at).await.unwrap();
    let running = match first
        .set_active_task(running_task.id(), at + SignedDuration::from_secs(1))
        .await
        .unwrap()
    {
        SetActiveTaskOutcome::Started { worklog } => worklog,
        _ => panic!("expected original timer"),
    };
    for starting in [false, true] {
        let mut client = RemoteApplication::connect(&server.endpoint())
            .await
            .unwrap();
        assert!(client.task_observation().is_none());
        assert!(client.tracking_observation().is_none());
        let error = if starting {
            client
                .set_active_task_with_expected_active(
                    target.id(),
                    None,
                    at + SignedDuration::from_secs(2),
                )
                .await
                .map(|_| ())
        } else {
            client
                .clear_active_task(WorklogId::generate(), at + SignedDuration::from_secs(2))
                .await
                .map(|_| ())
        }
        .unwrap_err();
        assert_eq!(
            error.failure().message(),
            "Tracking state changed in another client. Refreshed state."
        );
        assert!(client.last_write_attempted());
        assert!(client.task_observation().is_some());
        assert_eq!(active_worklog(&client).as_ref().unwrap().id(), running.id());
        let active_task_id = active_worklog(&client).as_ref().unwrap().task_id();
        assert!(
            task_items(&client)
                .iter()
                .any(|item| item.task.id() == active_task_id)
        );
    }
    let mut initial = RemoteApplication::connect(&server.endpoint())
        .await
        .unwrap();
    assert!(matches!(
        initial
            .set_active_task(target.id(), at + SignedDuration::from_secs(3))
            .await
            .unwrap(),
        SetActiveTaskOutcome::Switched { .. }
    ));
    assert!(initial.task_observation().is_some());
    assert_eq!(
        active_worklog(&initial).as_ref().unwrap().task_id(),
        target.id()
    );
}

#[tokio::test]
async fn a_tracking_read_leaves_the_tasks_unloaded_until_the_task_list_read() {
    let server = TestServer::start();
    let mut client = RemoteApplication::connect(&server.endpoint())
        .await
        .unwrap();
    client.refresh_tracking().await.unwrap();
    assert!(client.task_observation().is_none());
    assert!(client.tracking_observation().is_some());
    assert!(active_worklog(&client).is_none());
    client.refresh_task_list().await.unwrap();
    assert!(client.task_observation().unwrap().is_empty());
}

#[tokio::test]
async fn coherent_tracking_command_adopts_the_task_pair_after_a_tracking_only_read() {
    let server = TestServer::start();
    let mut first = connected(&server.endpoint()).await.unwrap();
    let at = Timestamp::from_second(1_800_000_000).unwrap();
    let task = first.create_task(name("Timer task"), at).await.unwrap();
    let mut client = RemoteApplication::connect(&server.endpoint())
        .await
        .unwrap();
    client.refresh_tracking().await.unwrap();
    assert!(client.task_observation().is_none());
    let started = client
        .set_active_task_with_expected_active(task.id(), None, at)
        .await
        .unwrap();
    assert!(matches!(started, SetActiveTaskOutcome::Started { .. }));
    assert_eq!(task_items(&client)[0].task.id(), task.id());
    assert!(client.tracking_observation().is_some());
}

/// A start without a reviewed timer needs a baseline pair; an invalid or unavailable pair stops it
/// before the write.
#[tokio::test]
async fn coherent_start_without_a_reviewed_timer_rejects_an_unavailable_pair_before_writing() {
    use axum::http::StatusCode;
    use std::sync::{
        Arc,
        atomic::{AtomicUsize, Ordering},
    };
    use tracker_domain::TaskId;
    use tracker_protocol::{TaskDto, TaskResourceDto, TrackingDto, WorklogDto};

    for catalog_unavailable in [false, true] {
        let writes = Arc::new(AtomicUsize::new(0));
        let catalog_reads = Arc::new(AtomicUsize::new(0));
        let target_reads = Arc::new(AtomicUsize::new(0));
        let at = Timestamp::from_second(1_800_000_000).unwrap();
        let task = TaskDto {
            id: TaskId::generate().to_string(),
            name: "Timer task".into(),
            archived: false,
            created_at: at,
            updated_at: at,
            latest_work_start: None,
            project_id: None,
        };
        let target = task.id.parse().unwrap();
        let catalog_task = task.clone();
        let router = healthy_router()
            .route(
                "/v1/tasks",
                get({
                    let reads = catalog_reads.clone();
                    move || {
                        let task = catalog_task.clone();
                        reads.fetch_add(1, Ordering::SeqCst);
                        async move {
                            (
                                if catalog_unavailable {
                                    StatusCode::SERVICE_UNAVAILABLE
                                } else {
                                    StatusCode::OK
                                },
                                // The timer names a task outside the catalog, so the pair is invalid.
                                Json(TaskListStateDto {
                                    tasks: vec![task],
                                    active_worklog: Some(WorklogDto {
                                        id: WorklogId::generate().to_string(),
                                        task_id: TaskId::generate().to_string(),
                                        start: at,
                                        end: None,
                                    }),
                                    projects: vec![],
                                }),
                            )
                        }
                    }
                }),
            )
            .route(
                "/v1/tasks/{id}",
                get({
                    let reads = target_reads.clone();
                    move || {
                        let task = task.clone();
                        reads.fetch_add(1, Ordering::SeqCst);
                        async move { Json(TaskResourceDto { task }) }
                    }
                }),
            )
            .route(
                "/v1/tracking",
                get(|| async {
                    Json(TrackingDto {
                        active_worklog: None,
                    })
                })
                .put({
                    let writes = writes.clone();
                    move || {
                        writes.fetch_add(1, Ordering::SeqCst);
                        async { StatusCode::INTERNAL_SERVER_ERROR }
                    }
                }),
            );
        let server = StubServer::from_router(router);
        let mut client = RemoteApplication::connect(&server.endpoint())
            .await
            .unwrap();

        client.set_active_task(target, at).await.unwrap_err();

        assert!(!client.last_write_attempted());
        assert_eq!(writes.load(Ordering::SeqCst), 0);
        assert_eq!(target_reads.load(Ordering::SeqCst), 0);
        assert!(catalog_reads.load(Ordering::SeqCst) > 0);
        assert!(client.task_observation().is_none());
        assert!(client.tracking_observation().is_none());
    }
}

/// Another client's correction of the running start does not reject a stop by worklog id.
#[tokio::test]
async fn coherent_tracking_only_stop_is_not_rejected_by_another_clients_correction() {
    let server = TestServer::start();
    let at = Timestamp::from_second(1_800_000_000).unwrap();
    let mut other = connected(&server.endpoint()).await.unwrap();
    let task = other.create_task(name("Timer task"), at).await.unwrap();
    let started = match other
        .set_active_task(task.id(), at + SignedDuration::from_secs(1))
        .await
        .unwrap()
    {
        SetActiveTaskOutcome::Started { worklog } => worklog,
        _ => panic!("expected a running timer"),
    };
    let mut client = RemoteApplication::connect(&server.endpoint())
        .await
        .unwrap();
    client.refresh_tracking().await.unwrap();
    assert!(client.task_observation().is_none());
    assert_eq!(active_worklog(&client), Some(started.clone()));
    let corrected = other
        .correct_worklog(
            started.id(),
            started.times(),
            WorklogTimes::new(at + SignedDuration::from_secs(2), None),
            at + SignedDuration::from_secs(3),
        )
        .await
        .unwrap();

    let outcome = client
        .clear_active_task(started.id(), at + SignedDuration::from_secs(4))
        .await
        .unwrap();

    let ClearActiveTaskOutcome::Stopped { worklog } = outcome else {
        panic!("expected the corrected timer to stop");
    };
    assert_eq!(worklog.start(), corrected.start());
    assert_eq!(worklog.end(), Some(at + SignedDuration::from_secs(4)));
    assert!(client.last_write_attempted());
    assert!(active_worklog(&client).is_none());
    assert!(client.task_observation().is_some());
    other.refresh_tracking().await.unwrap();
    assert!(active_worklog(&other).is_none());
}

/// Another client's rename of the target task does not reject a start.
#[tokio::test]
async fn a_start_is_not_rejected_by_another_clients_rename() {
    let server = TestServer::start();
    let at = Timestamp::from_second(1_800_000_000).unwrap();
    let mut other = connected(&server.endpoint()).await.unwrap();
    let task = other.create_task(name("Reviewed task"), at).await.unwrap();
    let mut client = RemoteApplication::connect(&server.endpoint())
        .await
        .unwrap();
    client.refresh_task_list().await.unwrap();
    assert_eq!(client.task(task.id()), Some(&task));
    let renamed = other
        .rename_task(
            task.id(),
            name("Changed task"),
            at + SignedDuration::from_secs(1),
        )
        .await
        .unwrap();

    let outcome = client
        .set_active_task_with_expected_active(task.id(), None, at + SignedDuration::from_secs(2))
        .await
        .unwrap();

    assert!(matches!(outcome, SetActiveTaskOutcome::Started { .. }));
    assert!(client.last_write_attempted());
    assert_eq!(client.task(task.id()), Some(&renamed));
    assert!(client.tracking_observation().is_some());
    other.refresh_tracking().await.unwrap();
    assert_eq!(
        active_worklog(&other).as_ref().unwrap().task_id(),
        task.id()
    );
}
