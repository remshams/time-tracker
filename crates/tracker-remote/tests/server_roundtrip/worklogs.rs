use axum::{
    Json,
    routing::{get, patch},
};
use jiff::{SignedDuration, Timestamp};
use tempfile::TempDir;
use tracker_application::{
    ClearActiveTaskOutcome, SetActiveTaskOutcome, TaskOrdering, WorklogCursor,
};
use tracker_domain::{WorklogId, WorklogTimes};
use tracker_protocol::TaskListStateDto;
use tracker_remote::RemoteApplication;
use tracker_remote::RemoteFailureKind;

use crate::support::{
    StubServer, TestServer, active_worklog, connected, healthy_router, name, task_worklog,
    with_json_resource,
};

#[tokio::test]
async fn task_history_rejects_other_scope_and_keeps_task_and_tracking_caches() {
    let server = TestServer::start();
    let mut first = connected(&server.endpoint()).await.unwrap();
    let at = Timestamp::from_second(1_800_000_000).unwrap();
    let requested = first.create_task(name("Requested"), at).await.unwrap();
    let active = first
        .create_task(name("Active"), at + SignedDuration::from_secs(1))
        .await
        .unwrap();
    let mut second = connected(&server.endpoint()).await.unwrap();
    let cursor = WorklogCursor {
        id: WorklogId::generate(),
        revision: 0,
    };
    assert!(
        second
            .worklogs_for_task(requested.id(), Some(&cursor))
            .await
            .is_err()
    );

    let requested_at = at + SignedDuration::from_secs(2);
    let requested_worklog = match first
        .set_active_task(requested.id(), requested_at)
        .await
        .unwrap()
    {
        SetActiveTaskOutcome::Started { worklog } => worklog,
        other => panic!("expected started worklog, got {other:?}"),
    };
    first
        .clear_active_task(requested_worklog.id(), at + SignedDuration::from_secs(3))
        .await
        .unwrap();
    let started_at = at + SignedDuration::from_secs(10);
    first
        .set_active_task(active.id(), started_at)
        .await
        .unwrap();
    let page = second
        .worklogs_for_task(requested.id(), None)
        .await
        .unwrap();
    assert_eq!(page.worklogs.len(), 1);
    assert!(page.adoption.is_none());
    assert!(matches!(
        second.current_tracking(),
        tracker_domain::TrackingState::Idle
    ));
    assert!(
        second
            .tasks(TaskOrdering::RecentlyWorked)
            .iter()
            .all(|item| item.latest_work_start.is_none())
    );
    second.refresh_task_list().await.unwrap();
    assert_eq!(
        second
            .tasks(TaskOrdering::RecentlyWorked)
            .iter()
            .find(|item| item.task.id() == active.id())
            .unwrap()
            .latest_work_start,
        Some(started_at)
    );
    assert_eq!(
        second
            .tasks(TaskOrdering::RecentlyWorked)
            .iter()
            .find(|item| item.task.id() == requested.id())
            .unwrap()
            .latest_work_start,
        Some(requested_at)
    );
    let current_page = second
        .worklogs_for_task(requested.id(), None)
        .await
        .unwrap();
    assert!(current_page.adoption.is_none());
    assert_eq!(
        second.task_item(requested.id()).unwrap().latest_work_start,
        Some(requested_at)
    );
    assert_eq!(
        second.task_item(active.id()).unwrap().latest_work_start,
        Some(started_at)
    );
}

#[tokio::test]
async fn task_history_returns_a_cursor_for_a_full_page() {
    let server = TestServer::start();
    let mut client = connected(&server.endpoint()).await.unwrap();
    let at = Timestamp::from_second(1_800_000_000).unwrap();
    let task = client.create_task(name("Paged history"), at).await.unwrap();
    for index in 0..51 {
        let start = at + SignedDuration::from_secs(2 * index + 1);
        let worklog = match client.set_active_task(task.id(), start).await.unwrap() {
            SetActiveTaskOutcome::Started { worklog } => worklog,
            other => panic!("expected started worklog, got {other:?}"),
        };
        client
            .clear_active_task(worklog.id(), start + SignedDuration::from_secs(1))
            .await
            .unwrap();
    }
    let first = client.worklogs_for_task(task.id(), None).await.unwrap();
    assert_eq!(first.worklogs.len(), 50);
    let cursor = first.next_cursor.expect("more worklogs remain");
    assert_eq!(cursor.id, first.worklogs.last().unwrap().id());
    let second = client
        .worklogs_for_task(task.id(), Some(&cursor))
        .await
        .unwrap();
    assert_eq!(second.worklogs.len(), 1);
    assert_ne!(first.worklogs[49].id(), second.worklogs[0].id());
}

#[tokio::test]
async fn global_history_keeps_task_cache_and_reports_exclude_the_end_instant() {
    let server = TestServer::start();
    let mut first = connected(&server.endpoint()).await.unwrap();
    let mut second = connected(&server.endpoint()).await.unwrap();
    let at = Timestamp::from_second(1_800_000_000).unwrap();
    let task = first.create_task(name("Shared report"), at).await.unwrap();
    let started = match first
        .set_active_task(task.id(), at + SignedDuration::from_secs(10))
        .await
        .unwrap()
    {
        SetActiveTaskOutcome::Started { worklog } => worklog,
        other => panic!("expected started worklog, got {other:?}"),
    };
    first
        .clear_active_task(started.id(), at + SignedDuration::from_secs(20))
        .await
        .unwrap();

    let feed = second.all_worklogs(None).await.unwrap();
    assert_eq!(feed.worklogs[0].id(), started.id());
    assert!(feed.task_items.is_empty());
    assert!(second.task(task.id()).is_none());
    assert_eq!(
        second
            .task_totals(
                at + SignedDuration::from_secs(15),
                at + SignedDuration::from_secs(20),
                at + SignedDuration::from_secs(30)
            )
            .await
            .unwrap()
            .total_us,
        5_000_000
    );
    assert_eq!(
        second
            .task_totals(
                at + SignedDuration::from_secs(20),
                at + SignedDuration::from_secs(30),
                at + SignedDuration::from_secs(30)
            )
            .await
            .unwrap()
            .total_us,
        0
    );
}

/// The server rejects a correction of outdated times, and recovery refreshes the affected caches.
#[tokio::test]
async fn outdated_correction_is_rejected_by_the_server_and_recovers_affected_caches() {
    let server = TestServer::start();
    let mut first = connected(&server.endpoint()).await.unwrap();
    let at = Timestamp::from_second(1_800_000_000).unwrap();
    let source = first.create_task(name("Source history"), at).await.unwrap();
    let timer = first.create_task(name("Other timer"), at).await.unwrap();
    let original = match first
        .set_active_task(source.id(), at + SignedDuration::from_secs(1))
        .await
        .unwrap()
    {
        SetActiveTaskOutcome::Started { worklog } => worklog,
        _ => panic!("expected start"),
    };
    first
        .clear_active_task(original.id(), at + SignedDuration::from_secs(5))
        .await
        .unwrap();
    let mut second = connected(&server.endpoint()).await.unwrap();
    let reviewed = second
        .worklogs_for_task(source.id(), None)
        .await
        .unwrap()
        .worklogs[0]
        .clone();
    first
        .correct_worklog(
            reviewed.id(),
            reviewed.times(),
            WorklogTimes::new(
                at + SignedDuration::from_secs(2),
                Some(at + SignedDuration::from_secs(5)),
            ),
            at + SignedDuration::from_secs(6),
        )
        .await
        .unwrap();
    first
        .set_active_task(timer.id(), at + SignedDuration::from_secs(7))
        .await
        .unwrap();
    let error = second
        .correct_worklog(
            reviewed.id(),
            reviewed.times(),
            WorklogTimes::new(
                at + SignedDuration::from_secs(3),
                Some(at + SignedDuration::from_secs(5)),
            ),
            at + SignedDuration::from_secs(8),
        )
        .await
        .unwrap_err();
    assert_eq!(
        error.failure().category(),
        tracker_application::ApplicationFailureCategory::WorklogChanged
    );
    assert!(!error.failure().recovery_failed());
    assert!(second.last_write_attempted());
    assert!(
        matches!(second.current_tracking(),tracker_domain::TrackingState::Running {worklog} if worklog.task_id()==timer.id())
    );
    assert_eq!(
        task_worklog(&mut second, source.id(), reviewed.id())
            .await
            .unwrap()
            .start(),
        at + SignedDuration::from_secs(2)
    );
}

/// The server rejects moves and deletions based on outdated worklog times.
#[tokio::test]
async fn outdated_worklog_moves_and_deletions_are_rejected_by_the_server() {
    use tracker_application::ApplicationFailureCategory;
    let server = TestServer::start();
    let mut first = connected(&server.endpoint()).await.unwrap();
    let at = Timestamp::from_second(1_800_000_000).unwrap();
    let source = first.create_task(name("Source task"), at).await.unwrap();
    let destination = first
        .create_task(name("Destination task"), at)
        .await
        .unwrap();
    let started = match first
        .set_active_task(source.id(), at + SignedDuration::from_secs(1))
        .await
        .unwrap()
    {
        SetActiveTaskOutcome::Started { worklog } => worklog,
        _ => panic!("expected start"),
    };
    let ClearActiveTaskOutcome::Stopped { worklog: reviewed } = first
        .clear_active_task(started.id(), at + SignedDuration::from_secs(5))
        .await
        .unwrap()
    else {
        panic!("expected stop");
    };
    let mut second = connected(&server.endpoint()).await.unwrap();
    let corrected = first
        .correct_worklog(
            reviewed.id(),
            reviewed.times(),
            WorklogTimes::new(
                at + SignedDuration::from_secs(2),
                Some(at + SignedDuration::from_secs(5)),
            ),
            at + SignedDuration::from_secs(6),
        )
        .await
        .unwrap();

    let moved = second
        .move_worklog(
            reviewed.id(),
            source.id(),
            reviewed.times(),
            destination.id(),
        )
        .await
        .unwrap_err();
    assert_eq!(
        moved.failure().category(),
        ApplicationFailureCategory::WorklogChanged
    );
    assert!(second.last_write_attempted());
    let deleted = second
        .delete_completed_worklog(reviewed.id(), source.id(), reviewed.times())
        .await
        .unwrap_err();
    assert_eq!(
        deleted.failure().category(),
        ApplicationFailureCategory::WorklogChanged
    );
    assert!(second.last_write_attempted());

    let stored = task_worklog(&mut first, source.id(), reviewed.id())
        .await
        .unwrap();
    assert_eq!(stored.task_id(), source.id());
    assert_eq!(stored.start(), corrected.start());
}

#[tokio::test]
async fn raced_worklog_recovery_retains_the_last_coherent_view() {
    use std::sync::{
        Arc,
        atomic::{AtomicBool, Ordering},
    };
    use tracker_protocol::{
        MutationDto, MutationResultDto, TaskDto, TrackingDto, WorklogChangeRequest, WorklogDto,
    };
    let at = Timestamp::from_second(1_800_000_000).unwrap();
    let task_id = tracker_domain::TaskId::generate();
    let id = WorklogId::generate();
    let committed = Arc::new(AtomicBool::new(false));
    let tasks_committed = committed.clone();
    let command_committed = committed.clone();
    let original = WorklogDto {
        id: id.to_string(),
        task_id: task_id.to_string(),
        start: at,
        end: Some(at + SignedDuration::from_secs(10)),
    };
    let for_patch = original.clone();
    let router = healthy_router()
        .route(
            "/v1/tasks",
            get(move || {
                let committed = tasks_committed.clone();
                async move {
                    let changed = committed.load(Ordering::SeqCst);
                    (
                        if changed {
                            axum::http::StatusCode::CONFLICT
                        } else {
                            axum::http::StatusCode::OK
                        },
                        Json(TaskListStateDto {
                            tasks: vec![TaskDto {
                                id: task_id.to_string(),
                                name: if changed {
                                    "Later task name"
                                } else {
                                    "Confirmed task name"
                                }
                                .into(),
                                archived: false,
                                created_at: at,
                                updated_at: at,
                                latest_work_start: None,
                                project_id: None,
                            }],
                            active_worklog: None,
                            projects: vec![],
                        }),
                    )
                }
            }),
        )
        .route(
            "/v1/tracking",
            get(|| async {
                Json(TrackingDto {
                    active_worklog: None,
                })
            }),
        )
        .route(
            "/v1/worklogs/{id}",
            patch(move |Json(body): Json<WorklogChangeRequest>| {
                let committed = command_committed.clone();
                let mut worklog = for_patch.clone();
                async move {
                    let WorklogChangeRequest::Correct {
                        replacement_start,
                        replacement_end,
                        guard,
                        ..
                    } = body
                    else {
                        panic!("expected correction")
                    };
                    worklog.start = replacement_start;
                    worklog.end = replacement_end;
                    committed.store(true, Ordering::SeqCst);
                    Json(MutationDto {
                        request_id: guard.request_id,
                        replayed: false,
                        result: MutationResultDto::Worklog(worklog),
                    })
                }
            }),
        );
    let server = StubServer::from_router(router);
    let mut client = connected(&server.endpoint()).await.unwrap();
    let corrected = client
        .correct_worklog(
            id,
            WorklogTimes::new(at, original.end),
            WorklogTimes::new(at + SignedDuration::from_secs(1), original.end),
            at + SignedDuration::from_secs(20),
        )
        .await
        .unwrap();
    assert!(committed.load(Ordering::SeqCst));
    assert!(client.last_write_attempted());
    assert_eq!(corrected.start(), at + SignedDuration::from_secs(1));
    assert_eq!(client.last_failure(), Some(RemoteFailureKind::Conflict));
    assert_eq!(
        client.task(task_id).unwrap().name().as_str(),
        "Confirmed task name"
    );
    assert!(active_worklog(&client).is_none());
}

#[tokio::test]
async fn history_rejects_an_unanchored_cursor() {
    use tracker_protocol::{WorklogCursorDto, WorklogPageDto};
    let requested = tracker_domain::TaskId::generate();
    let dto = WorklogPageDto {
        worklogs: vec![],
        next_cursor: Some(WorklogCursorDto {
            id: WorklogId::generate().to_string(),
            revision: 1,
        }),
    };
    let server = with_json_resource("/v1/worklogs", serde_json::to_value(dto).unwrap());
    let mut client = RemoteApplication::connect(&server.endpoint())
        .await
        .unwrap();
    let error = client.worklogs_for_task(requested, None).await.unwrap_err();
    assert_eq!(
        error.failure().source(),
        tracker_application::ApplicationFailureSource::RemoteProtocol
    );
    assert!(client.task_observation().is_none());
    assert!(client.tracking_observation().is_none());
}

#[tokio::test]
async fn history_rejects_malformed_pages_after_a_valid_read() {
    use std::sync::{
        Arc,
        atomic::{AtomicUsize, Ordering},
    };
    use tracker_protocol::{WorklogCursorDto, WorklogDto, WorklogPageDto};
    let at = Timestamp::from_second(1_800_000_000).unwrap();
    let requested = tracker_domain::TaskId::generate();
    let valid = WorklogPageDto {
        worklogs: vec![WorklogDto {
            id: WorklogId::generate().to_string(),
            task_id: requested.to_string(),
            start: at,
            end: Some(at + SignedDuration::from_secs(10)),
        }],
        next_cursor: None,
    };
    let mut invalid_id = valid.clone();
    invalid_id.worklogs[0].id = "invalid worklog id".into();
    let mut invalid_task = valid.clone();
    invalid_task.worklogs[0].task_id = "invalid task id".into();
    let mut backwards = valid.clone();
    backwards.worklogs[0].end = Some(at - SignedDuration::from_secs(1));
    let mut zero = valid.clone();
    zero.worklogs[0].end = Some(at);
    let mut collapsed = valid.clone();
    collapsed.worklogs[0].end = Some(at + SignedDuration::from_nanos(999));
    let mut wrong_scope = valid.clone();
    wrong_scope.worklogs[0].task_id = tracker_domain::TaskId::generate().to_string();
    let mut invalid_cursor = valid.clone();
    invalid_cursor.next_cursor = Some(WorklogCursorDto {
        id: "invalid cursor id".into(),
        revision: 1,
    });
    let invalid_global_cursor = invalid_cursor.clone();
    let mut negative_cursor = valid.clone();
    negative_cursor.next_cursor = Some(WorklogCursorDto {
        id: valid.worklogs[0].id.clone(),
        revision: -1,
    });
    let mut wrong_anchor = valid.clone();
    wrong_anchor.next_cursor = Some(WorklogCursorDto {
        id: WorklogId::generate().to_string(),
        revision: 0,
    });
    for (global, invalid) in [
        (false, invalid_id),
        (false, invalid_task),
        (false, backwards),
        (false, zero),
        (false, collapsed),
        (false, negative_cursor),
        (false, wrong_anchor),
        (false, wrong_scope),
        (false, invalid_cursor),
        (true, invalid_global_cursor),
    ] {
        let reads = Arc::new(AtomicUsize::new(0));
        let valid_for_get = valid.clone();
        let server = StubServer::from_router(healthy_router().route(
            "/v1/worklogs",
            get(move || {
                let reads = reads.clone();
                let valid = valid_for_get.clone();
                let invalid = invalid.clone();
                async move {
                    Json(if reads.fetch_add(1, Ordering::SeqCst) == 0 {
                        valid
                    } else {
                        invalid
                    })
                }
            }),
        ));
        let mut client = RemoteApplication::connect(&server.endpoint())
            .await
            .unwrap();
        if global {
            let page = client.all_worklogs(None).await.unwrap();
            assert_eq!(page.worklogs[0].id().to_string(), valid.worklogs[0].id);
            assert!(client.all_worklogs(None).await.is_err());
        } else {
            let page = client.worklogs_for_task(requested, None).await.unwrap();
            assert_eq!(page.worklogs[0].id().to_string(), valid.worklogs[0].id);
            assert!(client.worklogs_for_task(requested, None).await.is_err());
        }
        assert_eq!(client.last_failure(), Some(RemoteFailureKind::Protocol));
    }
}

#[tokio::test]
async fn remote_split_moves_tracking_and_reports_stale_reviews() {
    use tracker_application::ApplicationFailureCategory;
    use tracker_domain::{TrackingState, Worklog, WorklogSplitHalf, WorklogSplitMove};

    let server = TestServer::start();
    let mut client = connected(&server.endpoint()).await.unwrap();
    let at = Timestamp::from_second(1_800_000_000).unwrap();
    let meeting = client.create_task(name("Meeting"), at).await.unwrap();
    let review = client.create_task(name("Review"), at).await.unwrap();
    let SetActiveTaskOutcome::Started { worklog: active } = client
        .set_active_task(meeting.id(), at + SignedDuration::from_secs(10))
        .await
        .unwrap()
    else {
        panic!("expected a started worklog");
    };
    let reviewed = active.clone();
    let later_id = WorklogId::generate();
    let split_at = at + SignedDuration::from_secs(20);

    let (earlier, later) = client
        .split_worklog(
            &reviewed,
            split_at,
            later_id,
            Some(WorklogSplitMove {
                half: WorklogSplitHalf::Later,
                destination_task_id: review.id(),
            }),
            at + SignedDuration::from_secs(30),
        )
        .await
        .unwrap();

    assert_eq!(
        earlier,
        Worklog::new(
            reviewed.id(),
            meeting.id(),
            reviewed.start(),
            Some(split_at)
        )
        .unwrap()
    );
    assert_eq!(later, Worklog::begin(later_id, review.id(), split_at));
    assert!(matches!(
        client.current_tracking(),
        TrackingState::Running { worklog } if worklog.id() == later_id
            && worklog.task_id() == review.id()
    ));

    let error = client
        .split_worklog(
            &reviewed,
            at + SignedDuration::from_secs(15),
            WorklogId::generate(),
            None,
            at + SignedDuration::from_secs(30),
        )
        .await
        .unwrap_err();
    assert_eq!(
        error.failure().category(),
        ApplicationFailureCategory::WorklogChanged
    );
    assert_eq!(client.last_failure(), None);
}

#[tokio::test]
async fn remote_split_rejects_invalid_times_before_sending() {
    use tracker_domain::{Worklog, WorklogSplitError};

    let server = StubServer::from_router(healthy_router());
    let mut client = RemoteApplication::connect(&server.endpoint())
        .await
        .unwrap();
    let at = Timestamp::from_second(1_800_000_000).unwrap();
    let reviewed = Worklog::new(
        WorklogId::generate(),
        tracker_domain::TaskId::generate(),
        at,
        Some(at + SignedDuration::from_secs(10)),
    )
    .unwrap();

    assert_eq!(
        client
            .split_worklog(
                &reviewed,
                at + SignedDuration::from_secs(10),
                WorklogId::generate(),
                None,
                at + SignedDuration::from_secs(20),
            )
            .await,
        Err(tracker_application::ApplicationError::InvalidWorklogSplit(
            WorklogSplitError::AtOrAfterEnd
        ))
    );
    let collapsed = Worklog::new(
        reviewed.id(),
        reviewed.task_id(),
        Timestamp::new(1_800_000_000, 100).unwrap(),
        Some(Timestamp::new(1_800_000_000, 900).unwrap()),
    )
    .unwrap();
    assert_eq!(
        client
            .split_worklog(
                &collapsed,
                at + SignedDuration::from_secs(5),
                WorklogId::generate(),
                None,
                at + SignedDuration::from_secs(20),
            )
            .await
            .unwrap_err()
            .failure()
            .category(),
        tracker_application::ApplicationFailureCategory::WorklogChanged
    );
    assert!(!client.last_write_attempted());
}

/// A command that fails before it sends anything doesn't keep the write state of the previous command.
#[tokio::test]
async fn a_split_refused_before_sending_clears_the_previous_write_attempt() {
    use tracker_domain::{Worklog, WorklogSplitError};

    let server = TestServer::start();
    let mut client = connected(&server.endpoint()).await.unwrap();
    let at = Timestamp::from_second(1_800_000_000).unwrap();
    let task = client.create_task(name("Meeting"), at).await.unwrap();
    assert!(client.last_write_attempted());
    let end = at + SignedDuration::from_secs(10);
    let reviewed = Worklog::new(WorklogId::generate(), task.id(), at, Some(end)).unwrap();

    let refused = client
        .split_worklog(&reviewed, end, WorklogId::generate(), None, end)
        .await;

    assert_eq!(
        refused,
        Err(tracker_application::ApplicationError::InvalidWorklogSplit(
            WorklogSplitError::AtOrAfterEnd
        ))
    );
    assert!(!client.last_write_attempted());
}

#[tokio::test]
async fn a_split_receipt_that_contradicts_the_command_is_a_protocol_failure() {
    use axum::routing::post;
    use tracker_application::ApplicationFailureSource;
    use tracker_domain::Worklog;
    use tracker_protocol::{MutationDto, MutationResultDto, SplitWorklogRequest, WorklogDto};

    let at = Timestamp::from_second(1_800_000_000).unwrap();
    let reviewed = Worklog::new(
        WorklogId::generate(),
        tracker_domain::TaskId::generate(),
        at,
        Some(at + SignedDuration::from_secs(10)),
    )
    .unwrap();
    let echoed = reviewed.clone();
    let server = StubServer::from_router(healthy_router().route(
        "/v1/worklogs/{id}/split",
        post(move |Json(body): Json<SplitWorklogRequest>| {
            let worklog = WorklogDto::from(&echoed);
            async move {
                Json(MutationDto {
                    request_id: body.guard.request_id,
                    replayed: false,
                    result: MutationResultDto::WorklogSplit {
                        earlier: worklog.clone(),
                        later: WorklogDto {
                            id: body.later_worklog_id,
                            ..worklog
                        },
                    },
                })
            }
        }),
    ));
    let mut client = RemoteApplication::connect(&server.endpoint())
        .await
        .unwrap();

    let error = client
        .split_worklog(
            &reviewed,
            at + SignedDuration::from_secs(5),
            WorklogId::generate(),
            None,
            at + SignedDuration::from_secs(20),
        )
        .await
        .unwrap_err();

    assert_eq!(
        error.failure().source(),
        ApplicationFailureSource::RemoteProtocol
    );
}

#[tokio::test]
async fn the_worklog_range_round_trips_with_archived_tasks_and_the_running_worklog() {
    let directory = TempDir::new().unwrap();
    let router =
        tracker_server::router_for_database(&directory.path().join("range.sqlite3")).unwrap();
    let server = StubServer::from_router(router);
    let at = Timestamp::from_second(1_800_000_000).unwrap();
    let mut client = connected(&server.endpoint()).await.unwrap();
    let old = client.create_task(name("Old"), at).await.unwrap();
    let current = client.create_task(name("Current"), at).await.unwrap();
    client
        .set_active_task(old.id(), at + SignedDuration::from_secs(10))
        .await
        .unwrap();
    client
        .set_active_task(current.id(), at + SignedDuration::from_secs(20))
        .await
        .unwrap();
    let archived = client
        .archive_task(old.id(), at + SignedDuration::from_secs(30))
        .await
        .unwrap();

    let rows = client
        .worklogs_in_range(
            at + SignedDuration::from_nanos(15_000_000_500),
            at + SignedDuration::from_secs(60),
        )
        .await
        .unwrap();

    assert_eq!(rows.len(), 2);
    assert_eq!(rows[0].task, archived);
    assert_eq!(
        rows[0].worklog.times(),
        WorklogTimes::new(
            at + SignedDuration::from_secs(10),
            Some(at + SignedDuration::from_secs(20))
        )
    );
    assert_eq!(rows[1].task.id(), current.id());
    assert!(rows[1].worklog.is_active());
    let from_the_switch = client
        .worklogs_in_range(
            at + SignedDuration::from_secs(20),
            at + SignedDuration::from_secs(25),
        )
        .await
        .unwrap();
    assert_eq!(from_the_switch.len(), 1);
    assert!(from_the_switch[0].worklog.is_active());
}

#[tokio::test]
async fn an_unreachable_server_fails_the_worklog_range_as_unavailable() {
    use tracker_application::ApplicationFailureSource;

    let at = Timestamp::from_second(1_800_000_000).unwrap();
    let mut client = RemoteApplication::disconnected("http://127.0.0.1:1/").unwrap();

    let error = client
        .worklogs_in_range(at, at + SignedDuration::from_secs(60))
        .await
        .unwrap_err();

    assert_eq!(
        error.failure().source(),
        ApplicationFailureSource::RemoteUnavailable
    );
}

#[tokio::test]
async fn a_worklog_range_for_other_bounds_is_a_protocol_failure() {
    use tracker_application::ApplicationFailureSource;
    use tracker_protocol::WorklogRangeDto;

    let server = StubServer::from_router(healthy_router().route(
        "/v1/state/worklog-range",
        get(|| async {
            let at = Timestamp::from_second(1).unwrap();
            Json(WorklogRangeDto {
                from: at,
                to: at,
                tasks: vec![],
                worklogs: vec![],
                projects: vec![],
            })
        }),
    ));
    let mut client = RemoteApplication::connect(&server.endpoint())
        .await
        .unwrap();
    let at = Timestamp::from_second(1_800_000_000).unwrap();

    let error = client
        .worklogs_in_range(at, at + SignedDuration::from_secs(60))
        .await
        .unwrap_err();

    assert_eq!(
        error.failure().source(),
        ApplicationFailureSource::RemoteProtocol
    );
}

#[tokio::test]
async fn a_worklog_range_read_after_an_outage_clears_the_failure_and_the_totals_cooldown() {
    use axum::{http::StatusCode, response::IntoResponse};
    use std::sync::{
        Arc,
        atomic::{AtomicUsize, Ordering},
    };
    use tracker_protocol::WorklogRangeDto;

    let at = Timestamp::from_second(1_800_000_000).unwrap();
    let range_reads = Arc::new(AtomicUsize::new(0));
    let totals_reads = Arc::new(AtomicUsize::new(0));
    let (range_counter, totals_counter) = (range_reads.clone(), totals_reads.clone());
    let server = StubServer::from_router(
        healthy_router()
            .route(
                "/v1/state/worklog-range",
                get(move || {
                    let first = range_counter.fetch_add(1, Ordering::SeqCst) == 0;
                    async move {
                        if first {
                            return StatusCode::SERVICE_UNAVAILABLE.into_response();
                        }
                        Json(WorklogRangeDto {
                            from: at,
                            to: at + SignedDuration::from_secs(60),
                            tasks: vec![],
                            worklogs: vec![],
                            projects: vec![],
                        })
                        .into_response()
                    }
                }),
            )
            .route(
                "/v1/state/daily-overview",
                get(move || {
                    totals_counter.fetch_add(1, Ordering::SeqCst);
                    async { StatusCode::SERVICE_UNAVAILABLE }
                }),
            ),
    );
    let mut client = RemoteApplication::connect(&server.endpoint())
        .await
        .unwrap();

    client
        .worklogs_in_range(at, at + SignedDuration::from_secs(60))
        .await
        .unwrap_err();
    assert_eq!(client.last_failure(), Some(RemoteFailureKind::Unavailable));
    let rows = client
        .worklogs_in_range(at, at + SignedDuration::from_secs(60))
        .await
        .unwrap();

    assert!(rows.is_empty());
    assert_eq!(client.last_failure(), None);
    let _ = client
        .refresh_task_list_with_totals(at, at + SignedDuration::from_hours(24), at)
        .await;
    assert_eq!(totals_reads.load(Ordering::SeqCst), 1);
}
