use axum::{Json, routing::get};
use jiff::{SignedDuration, Timestamp};
use tracker_domain::WorklogId;
use tracker_protocol::TaskListStateDto;
use tracker_protocol::timestamp::format_with_offset;
use tracker_remote::RemoteApplication;
use tracker_remote::RemoteFailureKind;

use crate::support::{
    StubServer, TestServer, active_worklog, connected, healthy_router, name, task_items,
};

#[tokio::test]
async fn aggregate_refresh_uses_one_read_and_preserves_confirmed_state_on_missing_route() {
    use axum::http::StatusCode;
    use std::sync::{
        Arc,
        atomic::{AtomicUsize, Ordering},
    };
    let reads = Arc::new(AtomicUsize::new(0));
    let count = reads.clone();
    let server = StubServer::from_router(healthy_router().route(
        "/v1/tasks",
        get(move || {
            let i = count.fetch_add(1, Ordering::SeqCst);
            async move {
                (
                    if i == 0 {
                        StatusCode::OK
                    } else {
                        StatusCode::NOT_FOUND
                    },
                    Json(TaskListStateDto {
                        tasks: vec![],
                        active_worklog: None,
                        projects: vec![],
                    }),
                )
            }
        }),
    ));
    let mut client = RemoteApplication::connect(&server.endpoint())
        .await
        .unwrap();
    assert!(client.tracking_observation().is_none());
    client.refresh_task_list().await.unwrap();
    let tasks = client.task_observation().map(<[_]>::to_vec);
    let tracking = client.tracking_observation().cloned();
    assert_eq!(reads.load(Ordering::SeqCst), 1);
    assert_eq!(
        client.current_tracking(),
        &tracker_domain::TrackingState::Idle
    );
    assert!(matches!(
        client.refresh_task_list().await,
        Err(tracker_remote::RemoteError::Http {
            status: StatusCode::NOT_FOUND,
            ..
        })
    ));
    assert_eq!(reads.load(Ordering::SeqCst), 2);
    assert_eq!(client.task_observation(), tasks.as_deref());
    assert_eq!(client.tracking_observation(), tracking.as_ref());
}

#[tokio::test]
async fn coherent_refresh_rejects_missing_or_archived_active_tasks_without_adopting_resources() {
    use tracker_protocol::{TaskDto, TaskListStateDto, TrackingDto, WorklogDto};
    let at = Timestamp::from_second(1_800_000_000).unwrap();
    let active_task_id = tracker_domain::TaskId::generate();
    for archived in [false, true] {
        let unrelated = TaskDto {
            id: tracker_domain::TaskId::generate().to_string(),
            name: "Unrelated task".into(),
            archived: false,
            created_at: at,
            updated_at: at,
            latest_work_start: None,
            project_id: None,
        };
        let mut tasks = vec![unrelated.clone()];
        if archived {
            tasks.push(TaskDto {
                id: active_task_id.to_string(),
                name: "Archived active task".into(),
                archived: true,
                ..unrelated
            });
        }
        let catalog = TaskListStateDto {
            tasks,
            active_worklog: None,
            projects: vec![],
        };
        let tracking = TrackingDto {
            active_worklog: Some(WorklogDto {
                id: WorklogId::generate().to_string(),
                task_id: active_task_id.to_string(),
                start: at,
                end: None,
            }),
        };
        let router = healthy_router().route(
            "/v1/tasks",
            get(move || {
                let state = TaskListStateDto {
                    tasks: catalog.tasks.clone(),
                    active_worklog: tracking.active_worklog.clone(),
                    projects: vec![],
                };
                async move { Json(state) }
            }),
        );
        let server = StubServer::from_router(router);
        let mut client = RemoteApplication::connect(&server.endpoint())
            .await
            .unwrap();
        assert!(matches!(
            client.refresh_task_list().await,
            Err(tracker_remote::RemoteError::Protocol(_))
        ));
        assert_eq!(client.last_failure(), Some(RemoteFailureKind::Protocol));
        assert!(task_items(&client).is_empty());
        assert!(active_worklog(&client).is_none());
        assert!(client.task_observation().is_none());
        assert!(client.tracking_observation().is_none());
    }
}

#[tokio::test]
#[ignore = "manual loopback measurement; timings are not a CI assertion"]
async fn measure_aggregate_reads_and_intervening_writes() {
    let server = TestServer::start();
    let at = Timestamp::from_second(1_800_000_000).unwrap();
    let mut writer = connected(&server.endpoint()).await.unwrap();
    for index in 0..100 {
        writer
            .create_task(name(&format!("Measurement task {index:03}")), at)
            .await
            .unwrap();
    }
    let task = task_items(&writer)[0].task.clone();
    writer.set_active_task(task.id(), at).await.unwrap();
    let http = reqwest::Client::new();
    let mut interval = reqwest::Url::parse(&server.endpoint()).unwrap();
    interval
        .query_pairs_mut()
        .append_pair("start", &format_with_offset(at))
        .append_pair(
            "end",
            &format_with_offset(at + SignedDuration::from_hours(1)),
        )
        .append_pair(
            "now",
            &format_with_offset(at + SignedDuration::from_mins(5)),
        );
    let query = format!("?{}", interval.query().unwrap());

    for (label, routes) in [
        ("task list", vec!["v1/tasks".to_owned()]),
        (
            "task list and totals",
            vec![
                "v1/tasks".to_owned(),
                format!("v1/reports/task-totals{query}"),
            ],
        ),
        (
            "aggregate daily overview",
            vec![format!("v1/state/daily-overview{query}")],
        ),
    ] {
        let mut durations = vec![];
        let mut bytes = 0;
        for sample in 0..55 {
            let started = std::time::Instant::now();
            let mut sample_bytes = 0;
            for route in &routes {
                sample_bytes += http
                    .get(format!("{}{route}", server.endpoint()))
                    .send()
                    .await
                    .unwrap()
                    .error_for_status()
                    .unwrap()
                    .bytes()
                    .await
                    .unwrap()
                    .len();
            }
            if sample >= 5 {
                durations.push(started.elapsed());
                bytes = sample_bytes;
            }
        }
        durations.sort();
        println!(
            "{label}: {} requests, {bytes} JSON bytes, p50 {:.3} ms, p95 {:.3} ms, 50 samples after 5 warmups",
            routes.len(),
            durations[25].as_secs_f64() * 1000.0,
            durations[47].as_secs_f64() * 1000.0
        );
    }
    let tasks: tracker_protocol::TaskListStateDto = http
        .get(format!("{}v1/tasks", server.endpoint()))
        .send()
        .await
        .unwrap()
        .json()
        .await
        .unwrap();
    writer
        .rename_task(
            task.id(),
            name("Renamed during refresh"),
            at + SignedDuration::from_secs(1),
        )
        .await
        .unwrap();
    let tracking: tracker_protocol::TrackingDto = http
        .get(format!("{}v1/tracking", server.endpoint()))
        .send()
        .await
        .unwrap()
        .json()
        .await
        .unwrap();
    let split_task = tasks
        .tasks
        .iter()
        .find(|item| item.id == task.id().to_string())
        .unwrap();
    assert_eq!(split_task.name, task.name().as_str());
    assert!(tracking.active_worklog.is_some());
    writer.refresh_task_list().await.unwrap();
    assert_eq!(
        writer.task(task.id()).unwrap().name().as_str(),
        "Renamed during refresh"
    );
    println!(
        "An intervening rename left the separate task read stale; the next task list returned the renamed task with tracking."
    );
}

#[tokio::test]
async fn aggregate_reads_remain_coherent_while_http_commands_switch_tracking() {
    let server = TestServer::start();
    let at = Timestamp::from_second(1_800_000_000).unwrap();
    let mut writer = connected(&server.endpoint()).await.unwrap();
    let first = writer.create_task(name("First timer"), at).await.unwrap();
    let second = writer.create_task(name("Second timer"), at).await.unwrap();
    writer.set_active_task(first.id(), at).await.unwrap();
    let mut reader = RemoteApplication::connect(&server.endpoint())
        .await
        .unwrap();
    let write = async {
        for index in 1..=20 {
            let task = if index % 2 == 0 {
                first.id()
            } else {
                second.id()
            };
            writer
                .set_active_task(task, at + SignedDuration::from_secs(index))
                .await
                .unwrap();
        }
    };
    let read = async {
        for index in 0..40 {
            if index % 2 == 0 {
                reader.refresh_task_list().await.unwrap();
            } else {
                reader
                    .refresh_task_list_with_totals(
                        at,
                        at + SignedDuration::from_mins(1),
                        at + SignedDuration::from_secs(30),
                    )
                    .await
                    .unwrap();
            }
            let active = active_worklog(&reader).unwrap();
            let task = reader.task_item(active.task_id()).unwrap();
            assert!(!task.task.is_archived());
            assert_eq!(task.latest_work_start, Some(active.start()));
            if index % 2 == 1 {
                assert_eq!(reader.report_observation().unwrap().total_us, 30_000_000);
            }
        }
    };
    tokio::join!(write, read);
}
