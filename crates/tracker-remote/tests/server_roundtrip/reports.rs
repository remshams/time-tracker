use axum::{Json, Router, routing::get};
use jiff::{SignedDuration, Timestamp};
use tracker_domain::WorklogId;
use tracker_protocol::DailyOverviewDto;
use tracker_remote::RemoteApplication;
use tracker_remote::RemoteFailureKind;

use crate::support::{
    StubServer, TestServer, active_worklog, connected, healthy_router, name, task_items,
    with_json_resource,
};

/// Checks that a collapsed report interval fails before attempting a server connection.
#[tokio::test]
async fn report_range_validation_uses_microseconds_before_connecting() {
    let mut client = RemoteApplication::disconnected("http://127.0.0.1:1/").unwrap();
    let start = Timestamp::new(100, 100).unwrap();
    let end = Timestamp::new(100, 900).unwrap();

    assert_eq!(
        client.task_totals(start, end, end).await,
        Err(tracker_application::ApplicationError::InvalidReportRange)
    );
    assert!(client.report_observation().is_none());
    assert!(matches!(
        client.refresh_task_list_with_totals(start, end, end).await,
        Err(tracker_remote::RemoteError::Protocol(message)) if message == "invalid report range"
    ));
    assert!(client.report_observation().is_none());
    assert!(client.task_observation().is_none());
    assert!(client.tracking_observation().is_none());
}

/// Timestamps in query strings keep chrono's text (ADR 0061): RFC 3339 with
/// `+00:00` and the fraction in groups of three digits.
#[tokio::test]
async fn query_timestamps_keep_their_wire_text() {
    use axum::extract::RawQuery;
    use std::sync::{Arc, Mutex};

    let queries = Arc::new(Mutex::new(Vec::<String>::new()));
    let capture = |queries: Arc<Mutex<Vec<String>>>| {
        get(move |RawQuery(query): RawQuery| async move {
            queries.lock().unwrap().push(query.unwrap_or_default());
            axum::http::StatusCode::SERVICE_UNAVAILABLE
        })
    };
    let server = StubServer::from_router(
        healthy_router()
            .route("/v1/reports/task-totals", capture(queries.clone()))
            .route("/v1/tasks/inactive-preview", capture(queries.clone()))
            .route("/v1/state/worklog-range", capture(queries.clone())),
    );
    let at = |seconds, nanos| Timestamp::new(seconds, nanos).unwrap();

    let mut client = RemoteApplication::connect(&server.endpoint())
        .await
        .unwrap();
    let _ = client
        .task_totals(at(100, 100_000_000), at(200, 0), at(300, 123_456_000))
        .await;
    let mut client = RemoteApplication::connect(&server.endpoint())
        .await
        .unwrap();
    let _ = client
        .preview_inactive_tasks_with_period(
            at(1_700_000_000, 120_000),
            tracker_domain::InactivityPeriod::new(7).unwrap(),
        )
        .await;
    let mut client = RemoteApplication::connect(&server.endpoint())
        .await
        .unwrap();
    let _ = client
        .worklogs_in_range(at(-62_198_755_200, 0), at(-1, 999_999_000))
        .await;

    assert_eq!(
        *queries.lock().unwrap(),
        [
            "start=1970-01-01T00%3A01%3A40.100%2B00%3A00\
             &end=1970-01-01T00%3A03%3A20%2B00%3A00\
             &now=1970-01-01T00%3A05%3A00.123456%2B00%3A00",
            "as_of=2023-11-14T22%3A13%3A20.000120%2B00%3A00&inactive_days=7",
            "from=-0001-01-01T00%3A00%3A00%2B00%3A00\
             &to=1969-12-31T23%3A59%3A59.999999%2B00%3A00",
        ]
    );
}

/// Invalid canonical input preserves network probes and existing availability state.
#[tokio::test]
async fn invalid_report_refreshes_do_not_contact_the_server_or_start_an_outage_cooldown() {
    use std::sync::{
        Arc,
        atomic::{AtomicUsize, Ordering},
    };

    let reads = Arc::new(AtomicUsize::new(0));
    let health_reads = reads.clone();
    let server = StubServer::from_router(Router::new().route(
        "/v1/health",
        get(move || {
            health_reads.fetch_add(1, Ordering::SeqCst);
            async { axum::http::StatusCode::SERVICE_UNAVAILABLE }
        }),
    ));
    let start = Timestamp::new(100, 100).unwrap();
    let end = Timestamp::new(100, 900).unwrap();
    let mut client = RemoteApplication::disconnected(&server.endpoint()).unwrap();
    let failure = client.last_failure();
    assert!(matches!(
        client.refresh_task_list_with_totals(start, end, end).await,
        Err(tracker_remote::RemoteError::Protocol(message)) if message == "invalid report range"
    ));
    assert_eq!(reads.load(Ordering::SeqCst), 0);
    assert_eq!(client.last_failure(), failure);
    let later = end + SignedDuration::from_secs(1);
    assert!(
        client
            .refresh_task_list_with_totals(start, later, later)
            .await
            .unwrap_err()
            .is_unavailable()
    );
    assert_eq!(reads.load(Ordering::SeqCst), 1);
    assert!(matches!(
        client.refresh_task_list_with_totals(start, end, end).await,
        Err(tracker_remote::RemoteError::Protocol(message)) if message == "invalid report range"
    ));
    assert_eq!(reads.load(Ordering::SeqCst), 1);
    assert_eq!(client.last_failure(), Some(RemoteFailureKind::Unavailable));
}

/// Checks that request bounds, returned cutoffs, and the retained report use identical precision.
#[tokio::test]
async fn report_request_and_echo_use_the_same_microsecond_context() {
    let server = TestServer::start();
    let mut client = RemoteApplication::connect(&server.endpoint())
        .await
        .unwrap();
    let start = Timestamp::new(100, 900).unwrap();
    let end = Timestamp::new(100, 2_100).unwrap();
    let now = Timestamp::new(100, 1_900).unwrap();

    let report = client.task_totals(start, end, now).await.unwrap();

    assert_eq!(report.start, Timestamp::from_second(100).unwrap());
    assert_eq!(report.end, Timestamp::new(100, 2_000).unwrap());
    assert_eq!(report.now, Timestamp::new(100, 1_000).unwrap());
    assert_eq!(client.report_observation(), Some(&report));
    assert!(client.task_observation().is_none());
    assert!(client.tracking_observation().is_none());

    client
        .refresh_task_list_with_totals(start, end, now)
        .await
        .unwrap();
    assert_eq!(client.report_observation().unwrap().start, report.start);
    assert_eq!(client.report_observation().unwrap().end, report.end);
    assert_eq!(client.report_observation().unwrap().now, report.now);
    assert!(client.task_observation().is_some());
    assert!(client.tracking_observation().is_some());
    assert_eq!(client.last_failure(), None);
    let confirmed = client.report_observation().cloned();
    assert!(
        client
            .refresh_task_list_with_totals(start, start, now)
            .await
            .is_err()
    );
    assert_eq!(client.last_failure(), None);
    assert_eq!(client.report_observation(), confirmed.as_ref());
}

#[tokio::test]
async fn unavailable_totals_reads_keep_the_cooldown_without_another_request() {
    use axum::http::StatusCode;
    use std::sync::{
        Arc,
        atomic::{AtomicUsize, Ordering},
    };

    let reads = Arc::new(AtomicUsize::new(0));
    let counter = reads.clone();
    let server = StubServer::from_router(healthy_router().route(
        "/v1/state/daily-overview",
        get(move || {
            counter.fetch_add(1, Ordering::SeqCst);
            async { StatusCode::SERVICE_UNAVAILABLE }
        }),
    ));
    let mut client = RemoteApplication::connect(&server.endpoint())
        .await
        .unwrap();
    let start = Timestamp::UNIX_EPOCH;
    let end = start + SignedDuration::from_hours(24);
    for _ in 0..2 {
        assert!(matches!(
            client
                .refresh_task_list_with_totals(start, end, start)
                .await,
            Err(tracker_remote::RemoteError::Unavailable(_))
                | Err(tracker_remote::RemoteError::Http {
                    status: StatusCode::SERVICE_UNAVAILABLE,
                    ..
                })
        ));
        assert_eq!(client.last_failure(), Some(RemoteFailureKind::Unavailable));
    }
    assert_eq!(reads.load(Ordering::SeqCst), 1);
    assert!(client.report_observation().is_none());
    assert!(client.tracking_observation().is_none());
}

#[tokio::test]
async fn report_and_history_reads_leave_caches_unchanged_and_never_authorize_a_stale_start() {
    let server = TestServer::start();
    let mut first = connected(&server.endpoint()).await.unwrap();
    let at = Timestamp::from_second(1_800_000_000).unwrap();
    let task = first.create_task(name("Reviewed task"), at).await.unwrap();
    let mut second = connected(&server.endpoint()).await.unwrap();
    let reviewed_tasks = second.task_observation().unwrap().to_vec();
    let reviewed_tracking = second.tracking_observation().cloned();
    first
        .rename_task(
            task.id(),
            name("Changed by other client"),
            at + SignedDuration::from_secs(1),
        )
        .await
        .unwrap();
    second
        .task_totals(at, at + SignedDuration::from_secs(10), at)
        .await
        .unwrap();
    assert!(second.all_worklogs(None).await.unwrap().worklogs.is_empty());
    second.worklogs_for_task(task.id(), None).await.unwrap();
    assert_eq!(second.task_observation(), Some(reviewed_tasks.as_slice()));
    assert_eq!(
        second.task(task.id()).unwrap().name().as_str(),
        "Reviewed task"
    );
    assert_eq!(second.tracking_observation().cloned(), reviewed_tracking);
    assert!(second.report_observation().is_some());
    second
        .rename_task_with_expected_name(
            task.id(),
            &name("Changed by other client"),
            name("Reviewed draft"),
            at + SignedDuration::from_secs(2),
        )
        .await
        .unwrap();
    second.refresh_task_list().await.unwrap();
    first
        .set_active_task(task.id(), at + SignedDuration::from_secs(3))
        .await
        .unwrap();
    assert!(
        second
            .set_active_task(task.id(), at + SignedDuration::from_secs(4))
            .await
            .is_err()
    );
    assert!(matches!(
        second.current_tracking(),
        tracker_domain::TrackingState::Running { .. }
    ));
}

#[tokio::test]
async fn independent_task_totals_keep_valid_rows_without_metadata_or_tracking_reads() {
    use tracker_protocol::{ReportDto, ReportRowDto};
    let at = Timestamp::from_second(1_800_000_000).unwrap();
    let id = tracker_domain::TaskId::generate();
    let expected = ReportDto {
        start: at,
        end: at + SignedDuration::from_secs(10),
        now: at,
        rows: vec![ReportRowDto {
            task_id: id.to_string(),
            duration_us: 5,
        }],
        total_us: 5,
    };
    let returned = expected.clone();
    let router = healthy_router().route(
        "/v1/reports/task-totals",
        get(move || {
            let response = returned.clone();
            async move { Json(response) }
        }),
    );
    let server = StubServer::from_router(router);
    let mut client = RemoteApplication::connect(&server.endpoint())
        .await
        .unwrap();
    let report = client
        .task_totals(at, at + SignedDuration::from_secs(10), at)
        .await
        .unwrap();
    assert_eq!(report, expected);
    assert_eq!(client.report_observation(), Some(&expected));
    assert!(client.task(id).is_none());
    assert!(client.task_observation().is_none());
    assert!(client.tracking_observation().is_none());
    assert!(client.read_task_item(id).await.is_err());
    assert_eq!(client.report_observation(), Some(&expected));
}

#[tokio::test]
async fn report_echoes_and_preview_echoes_must_match_the_original_query() {
    use tracker_protocol::{InactiveTaskPreviewDto, ReportDto};
    let at = Timestamp::from_second(1_800_000_000).unwrap();
    let valid = ReportDto {
        start: at,
        end: at + SignedDuration::from_secs(10),
        now: at,
        rows: vec![],
        total_us: 0,
    };
    for dto in [
        ReportDto {
            start: at - SignedDuration::from_secs(1),
            ..valid.clone()
        },
        ReportDto {
            end: at + SignedDuration::from_secs(11),
            ..valid.clone()
        },
        ReportDto {
            now: at + SignedDuration::from_secs(1),
            ..valid
        },
    ] {
        let server = with_json_resource(
            "/v1/reports/task-totals",
            serde_json::to_value(dto).unwrap(),
        );
        let mut client = RemoteApplication::connect(&server.endpoint())
            .await
            .unwrap();
        assert!(
            client
                .task_totals(at, at + SignedDuration::from_secs(10), at)
                .await
                .is_err()
        );
        assert!(client.report_observation().is_none());
    }
    let valid = InactiveTaskPreviewDto {
        as_of: at,
        inactive_days: 7,
        count: 0,
        candidate_task_ids: vec![],
    };
    for dto in [
        InactiveTaskPreviewDto {
            as_of: at + SignedDuration::from_secs(1),
            ..valid.clone()
        },
        InactiveTaskPreviewDto {
            inactive_days: 14,
            ..valid
        },
    ] {
        let server = with_json_resource(
            "/v1/tasks/inactive-preview",
            serde_json::to_value(dto).unwrap(),
        );
        let mut client = RemoteApplication::connect(&server.endpoint())
            .await
            .unwrap();
        assert!(
            client
                .preview_inactive_tasks_with_period(
                    at,
                    tracker_domain::InactivityPeriod::new(7).unwrap()
                )
                .await
                .is_err()
        );
        assert_eq!(client.last_failure(), Some(RemoteFailureKind::Protocol));
    }
}

/// Invalid daily overviews keep the confirmed task list, tracking and totals.
#[tokio::test]
async fn task_list_totals_refreshes_publish_together_and_keep_confirmed_resources_on_failure() {
    use std::sync::{
        Arc,
        atomic::{AtomicUsize, Ordering},
    };
    use tracker_domain::{TaskId, TrackingState};
    use tracker_protocol::{ReportDto, ReportRowDto, TaskDto, WorklogDto};
    let mode = Arc::new(AtomicUsize::new(0));
    let reads = Arc::new(AtomicUsize::new(0));
    let response_mode = mode.clone();
    let response_reads = reads.clone();
    let at = Timestamp::from_second(1_800_000_000).unwrap();
    let task_id = TaskId::generate();
    let server = StubServer::from_router(healthy_router().route(
        "/v1/state/daily-overview",
        get(move || {
            let mode = response_mode.load(Ordering::SeqCst);
            response_reads.fetch_add(1, Ordering::SeqCst);
            async move {
                Json(DailyOverviewDto {
                    tasks: if mode == 2 {
                        vec![]
                    } else {
                        vec![TaskDto {
                            id: task_id.to_string(),
                            name: "Timer task".into(),
                            archived: mode == 3,
                            created_at: at,
                            updated_at: at,
                            latest_work_start: Some(at),
                            project_id: None,
                        }]
                    },
                    active_worklog: (mode >= 2).then(|| WorklogDto {
                        id: WorklogId::generate().to_string(),
                        task_id: task_id.to_string(),
                        start: at,
                        end: None,
                    }),
                    totals: ReportDto {
                        start: if mode == 6 {
                            at - SignedDuration::from_secs(1)
                        } else {
                            at
                        },
                        end: if mode == 7 {
                            at + SignedDuration::from_hours(2)
                        } else {
                            at + SignedDuration::from_hours(1)
                        },
                        now: if mode == 1 {
                            at + SignedDuration::from_secs(1)
                        } else {
                            at
                        },
                        // Mode 8 reports time for a task that the list lacks.
                        rows: if mode == 8 {
                            vec![ReportRowDto {
                                task_id: TaskId::generate().to_string(),
                                duration_us: 1,
                            }]
                        } else {
                            vec![]
                        },
                        total_us: if mode == 5 || mode == 8 { 1 } else { 0 },
                    },
                    projects: vec![],
                })
            }
        }),
    ));
    let mut client = RemoteApplication::disconnected(&server.endpoint()).unwrap();
    let end = at + SignedDuration::from_hours(1);
    client
        .refresh_task_list_with_totals(at, end, at)
        .await
        .unwrap();
    assert_eq!(task_items(&client)[0].task.id(), task_id);
    assert_eq!(reads.load(Ordering::SeqCst), 1);
    assert_eq!(client.tracking_observation(), Some(&TrackingState::Idle));
    assert_eq!(client.report_observation().unwrap().total_us, 0);
    let tasks = client.task_observation().map(<[_]>::to_vec);
    let tracking = client.tracking_observation().cloned();
    let report = client.report_observation().cloned();
    let confirmed = report
        .as_ref()
        .expect("the daily overview publishes a report observation");
    assert_eq!(confirmed.start, at);
    assert_eq!(confirmed.end, at + SignedDuration::from_hours(1));
    assert_eq!(confirmed.now, at);
    for invalid_mode in [1, 2, 3, 5, 6, 7, 8] {
        mode.store(invalid_mode, Ordering::SeqCst);
        let before = reads.load(Ordering::SeqCst);
        client
            .refresh_task_list_with_totals(at, end, at)
            .await
            .unwrap_err();
        assert_eq!(reads.load(Ordering::SeqCst), before + 1);
        assert_eq!(client.tracking_observation(), tracking.as_ref());
        assert_eq!(client.report_observation(), report.as_ref());
        assert_eq!(client.task_observation(), tasks.as_deref());
    }
    mode.store(4, Ordering::SeqCst);
    client
        .refresh_task_list_with_totals(at, end, at)
        .await
        .unwrap();
    assert_eq!(active_worklog(&client).unwrap().task_id(), task_id);
    assert_eq!(task_items(&client)[0].task.id(), task_id);
    assert!(client.report_observation().is_some());
    assert_eq!(client.last_failure(), None);
}
