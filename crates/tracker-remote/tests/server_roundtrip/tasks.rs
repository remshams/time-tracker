use axum::{Json, routing::get};
use jiff::{SignedDuration, Timestamp};
use tempfile::TempDir;
use tracker_application::{SetActiveTaskOutcome, TaskOrdering};
use tracker_remote::RemoteApplication;
use tracker_remote::RemoteFailureKind;

use crate::support::{
    StubServer, TestServer, connected, healthy_router, name, task_items, with_json_resource,
};

/// The server rejects an outdated reviewed name and the client reports the attempt.
#[tokio::test]
async fn rejected_rename_reports_the_attempt() {
    let server = TestServer::start();
    let mut client = connected(&server.endpoint()).await.unwrap();
    let at = Timestamp::from_second(1_800_000_000).unwrap();
    let task = client.create_task(name("Project work"), at).await.unwrap();
    assert!(client.last_write_attempted());

    let error = client
        .rename_task_with_expected_name(
            task.id(),
            &name("Previously reviewed name"),
            name("Renamed work"),
            at + SignedDuration::from_secs(1),
        )
        .await
        .unwrap_err();
    assert_eq!(
        error.failure().category(),
        tracker_application::ApplicationFailureCategory::General
    );
    assert_eq!(error.failure().message(), "Task changed in another client");
    assert!(!error.failure().recovery_failed());
    assert!(client.last_write_attempted());
    assert_eq!(
        client.task(task.id()).unwrap().name().as_str(),
        "Project work"
    );
}

#[tokio::test]
async fn a_refused_creation_succeeds_after_the_server_restarts() {
    let mut server = TestServer::start();
    let mut client = connected(&server.endpoint()).await.unwrap();
    let at = Timestamp::from_second(1_800_000_000).unwrap();
    server.stop();
    assert!(
        client
            .create_task(name("Created after restart"), at)
            .await
            .is_err()
    );

    server.restart();
    let created = client
        .create_task(name("Created after restart"), at)
        .await
        .unwrap();
    assert_eq!(created.name().as_str(), "Created after restart");
    let observer = connected(&server.endpoint()).await.unwrap();
    assert_eq!(
        observer
            .tasks(TaskOrdering::RecentlyCreated)
            .into_iter()
            .filter(|item| item.task.name().as_str() == "Created after restart")
            .count(),
        1
    );
}

#[tokio::test]
async fn rename_with_an_outdated_reviewed_name_fails_and_the_retry_with_the_current_name_succeeds()
{
    let server = TestServer::start();
    let mut first = connected(&server.endpoint()).await.unwrap();
    let at = Timestamp::from_second(1_800_000_000).unwrap();
    let task = first.create_task(name("Shared task"), at).await.unwrap();
    let mut second = connected(&server.endpoint()).await.unwrap();

    first
        .rename_task(
            task.id(),
            name("Updated by first"),
            at + SignedDuration::from_secs(1),
        )
        .await
        .unwrap();
    assert!(
        second
            .rename_task_with_expected_name(
                task.id(),
                task.name(),
                name("Updated by second"),
                at + SignedDuration::from_secs(2)
            )
            .await
            .is_err()
    );
    assert_eq!(
        second.task(task.id()).unwrap().name().as_str(),
        "Updated by first"
    );
    second
        .rename_task_with_expected_name(
            task.id(),
            &name("Updated by first"),
            name("Updated by second"),
            at + SignedDuration::from_secs(3),
        )
        .await
        .unwrap();
    first.refresh_task_list().await.unwrap();
    assert_eq!(
        first.task(task.id()).unwrap().name().as_str(),
        "Updated by second"
    );
}

/// Unguarded commands send no reviewed name, so they apply after another client's rename and
/// need no task read first, even without a cached catalog.
#[tokio::test]
async fn unguarded_rename_and_archive_apply_after_another_clients_rename_without_a_read() {
    use std::sync::{Arc, Mutex};
    let directory = TempDir::new().unwrap();
    let router =
        tracker_server::router_for_database(&directory.path().join("remote.sqlite3")).unwrap();
    let requests = Arc::new(Mutex::new(Vec::<String>::new()));
    let recorder = requests.clone();
    let router = router.layer(axum::middleware::from_fn(
        move |request: axum::extract::Request, next: axum::middleware::Next| {
            let recorder = recorder.clone();
            async move {
                if request.uri().path() != "/v1/health" {
                    recorder.lock().unwrap().push(format!(
                        "{} {}",
                        request.method(),
                        request.uri().path()
                    ));
                }
                next.run(request).await
            }
        },
    ));
    let server = StubServer::from_router(router);
    let at = Timestamp::from_second(1_800_000_000).unwrap();
    let mut other = connected(&server.endpoint()).await.unwrap();
    let task = other.create_task(name("Reviewed task"), at).await.unwrap();
    other
        .rename_task(
            task.id(),
            name("Other client task"),
            at + SignedDuration::from_secs(1),
        )
        .await
        .unwrap();
    let mut client = RemoteApplication::connect(&server.endpoint())
        .await
        .unwrap();
    let command = format!("PATCH /v1/tasks/{}", task.id());

    requests.lock().unwrap().clear();
    let renamed = client
        .rename_task(
            task.id(),
            name("Unguarded rename"),
            at + SignedDuration::from_secs(2),
        )
        .await
        .unwrap();
    assert_eq!(renamed.name().as_str(), "Unguarded rename");
    assert_eq!(requests.lock().unwrap().first(), Some(&command));

    requests.lock().unwrap().clear();
    let archived = client
        .archive_task(task.id(), at + SignedDuration::from_secs(3))
        .await
        .unwrap();
    assert!(archived.is_archived());
    assert_eq!(archived.name().as_str(), "Unguarded rename");
    assert_eq!(requests.lock().unwrap().first(), Some(&command));

    other.refresh_task_list().await.unwrap();
    let stored = other.task(task.id()).unwrap();
    assert_eq!(stored.name().as_str(), "Unguarded rename");
    assert!(stored.is_archived());
}

#[tokio::test]
async fn concurrent_restart_between_stop_and_archive_is_rejected() {
    let server = TestServer::start();
    let mut first = connected(&server.endpoint()).await.unwrap();
    let at = Timestamp::from_second(1_800_000_000).unwrap();
    let task = first.create_task(name("Timer task"), at).await.unwrap();
    let worklog = match first
        .set_active_task(task.id(), at + SignedDuration::from_secs(1))
        .await
        .unwrap()
    {
        SetActiveTaskOutcome::Started { worklog } => worklog,
        _ => panic!("expected start"),
    };
    first
        .clear_active_task(worklog.id(), at + SignedDuration::from_secs(2))
        .await
        .unwrap();
    let mut second = connected(&server.endpoint()).await.unwrap();
    second
        .set_active_task(task.id(), at + SignedDuration::from_secs(3))
        .await
        .unwrap();
    let error = first
        .archive_task(task.id(), at + SignedDuration::from_secs(4))
        .await
        .unwrap_err();
    assert_eq!(
        error.failure().category(),
        tracker_application::ApplicationFailureCategory::ActiveTask
    );
    assert!(!first.task(task.id()).unwrap().is_archived());
}

#[tokio::test]
async fn replayed_receipt_returns_original_result_without_overwriting_a_newer_read() {
    use std::sync::{Arc, Mutex};
    use tracker_protocol::{
        CreateTaskRequest, MutationDto, MutationResultDto, TaskDto, TaskListStateDto,
    };
    let current = Arc::new(Mutex::new(Vec::<TaskDto>::new()));
    let for_get = current.clone();
    let for_post = current.clone();
    let router = healthy_router().route(
        "/v1/tasks",
        get(move || {
            let current = for_get.clone();
            async move {
                Json(TaskListStateDto {
                    tasks: current.lock().unwrap().clone(),
                    active_worklog: None,
                    projects: vec![],
                })
            }
        })
        .post(move |Json(body): Json<CreateTaskRequest>| {
            let current = for_post.clone();
            async move {
                let task = TaskDto {
                    id: body.task_id,
                    name: body.name,
                    archived: false,
                    created_at: body.occurred_at,
                    updated_at: body.occurred_at,
                    latest_work_start: None,
                    project_id: None,
                };
                *current.lock().unwrap() = vec![TaskDto {
                    name: "Renamed after original command".into(),
                    updated_at: task.updated_at + SignedDuration::from_secs(1),
                    ..task.clone()
                }];
                Json(MutationDto {
                    request_id: body.guard.request_id,
                    replayed: true,
                    result: MutationResultDto::Task(task),
                })
            }
        }),
    );
    let server = StubServer::from_router(router);
    let mut client = RemoteApplication::connect(&server.endpoint())
        .await
        .unwrap();
    let task = client
        .create_task(name("Original command result"), Timestamp::now())
        .await
        .unwrap();
    assert_eq!(task.name().as_str(), "Original command result");
    assert_eq!(
        client.task(task.id()).unwrap().name().as_str(),
        "Renamed after original command"
    );
}

/// An uncertain creation reports its error and rereads the task list. The next
/// creation is a new one, whether or not the server saved the first or the
/// read succeeded.
#[tokio::test]
async fn a_creation_with_a_lost_receipt_does_not_block_another_one() {
    use axum::{
        http::{Method, StatusCode},
        response::IntoResponse,
    };
    use std::sync::{
        Arc,
        atomic::{AtomicBool, Ordering},
    };
    use tracker_application::ApplicationError;

    for (saved, read_fails) in [(true, false), (false, false), (true, true)] {
        let context = format!("saved: {saved}, read fails: {read_fails}");
        let fail_read = Arc::new(AtomicBool::new(false));
        let lose_receipt = Arc::new(AtomicBool::new(true));
        let directory = TempDir::new().unwrap();
        let router = tracker_server::router_for_database(&directory.path().join("lost.sqlite3"))
            .unwrap()
            .layer(axum::middleware::from_fn(
                move |request: axum::extract::Request, next: axum::middleware::Next| {
                    let lost = request.method() == Method::POST
                        && lose_receipt.swap(false, Ordering::SeqCst);
                    if lost {
                        fail_read.store(read_fails, Ordering::SeqCst);
                    }
                    let refused =
                        request.method() == Method::GET && fail_read.swap(false, Ordering::SeqCst);
                    async move {
                        if refused {
                            return StatusCode::SERVICE_UNAVAILABLE.into_response();
                        }
                        if lost && !saved {
                            return "lost receipt".into_response();
                        }
                        let response = next.run(request).await;
                        if lost {
                            return "lost receipt".into_response();
                        }
                        response
                    }
                },
            ));
        let server = StubServer::from_router(router);
        let mut client = connected(&server.endpoint()).await.unwrap();
        let at = Timestamp::from_second(1_800_000_000).unwrap();
        let error = client
            .create_task(name("Uncertain task"), at)
            .await
            .unwrap_err();
        let primary = match &error {
            ApplicationError::Recovery { primary, .. } => primary,
            error => error,
        };
        assert!(
            matches!(primary, ApplicationError::RemoteProtocol(_)),
            "{context}"
        );
        assert_eq!(error.failure().recovery_failed(), read_fails, "{context}");
        assert!(client.last_write_attempted(), "{context}");
        let names = |client: &RemoteApplication| -> Vec<String> {
            client
                .tasks(TaskOrdering::RecentlyCreated)
                .iter()
                .map(|item| item.task.name().as_str().to_owned())
                .collect()
        };
        let stored: &[&str] = if saved { &["Uncertain task"] } else { &[] };
        let shown = if read_fails { &[] } else { stored };
        assert_eq!(names(&client), shown, "{context}");

        for (seconds, next) in [(1, "Different task"), (2, "Uncertain task")] {
            let created_at = at + SignedDuration::from_secs(seconds);
            let created = client.create_task(name(next), created_at).await.unwrap();
            assert_eq!(created.name().as_str(), next, "{context}");
            assert_eq!(created.created_at(), created_at, "{context}");
        }
        let expected = [&["Uncertain task", "Different task"], stored].concat();
        assert_eq!(names(&client), expected, "{context}");
    }
}

#[tokio::test]
async fn individual_resources_reject_wrong_ids_and_domain_values() {
    use tracker_protocol::{TaskDto, TaskResourceDto};
    let at = Timestamp::from_second(1_800_000_000).unwrap();
    let task_id = tracker_domain::TaskId::generate();
    let task = TaskDto {
        id: task_id.to_string(),
        name: "Individual task".into(),
        archived: false,
        created_at: at,
        updated_at: at,
        latest_work_start: None,
        project_id: None,
    };
    for dto in [
        TaskResourceDto {
            task: TaskDto {
                id: tracker_domain::TaskId::generate().to_string(),
                ..task.clone()
            },
        },
        TaskResourceDto {
            task: TaskDto {
                name: "Bad\u{1b}name".into(),
                ..task
            },
        },
    ] {
        let server = with_json_resource(
            &format!("/v1/tasks/{task_id}"),
            serde_json::to_value(dto).unwrap(),
        );
        let mut client = RemoteApplication::connect(&server.endpoint())
            .await
            .unwrap();
        assert!(client.read_task(task_id).await.is_err());
        assert!(client.task(task_id).is_none());
        assert_eq!(client.last_failure(), Some(RemoteFailureKind::Protocol));
    }
}

#[tokio::test]
async fn archive_confirmation_preserves_the_name_reviewed_before_polling() {
    let server = TestServer::start();
    let mut first = connected(&server.endpoint()).await.unwrap();
    let at = Timestamp::from_second(1_800_000_000).unwrap();
    let task = first
        .create_task(name("Reviewed archive task"), at)
        .await
        .unwrap();
    let mut second = connected(&server.endpoint()).await.unwrap();
    first
        .rename_task(
            task.id(),
            name("Renamed archive task"),
            at + SignedDuration::from_secs(1),
        )
        .await
        .unwrap();
    second.refresh_task_list().await.unwrap();
    let error = second
        .archive_task_with_expected_name(task.id(), task.name(), at + SignedDuration::from_secs(2))
        .await
        .unwrap_err();
    assert_eq!(error.failure().message(), "Task changed in another client");
    assert!(second.last_write_attempted());
    first.refresh_task_list().await.unwrap();
    assert!(!first.task(task.id()).unwrap().is_archived());
    second
        .archive_task_with_expected_name(
            task.id(),
            &name("Renamed archive task"),
            at + SignedDuration::from_secs(3),
        )
        .await
        .unwrap();
    first.refresh_task_list().await.unwrap();
    assert!(first.task(task.id()).unwrap().is_archived());
}

#[tokio::test]
async fn individual_task_reads_keep_the_catalog_data_separate() {
    let server = TestServer::start();
    let mut first = connected(&server.endpoint()).await.unwrap();
    let at = Timestamp::from_second(1_800_000_000).unwrap();
    let task = first
        .create_task(name("Catalog observation"), at)
        .await
        .unwrap();
    let mut second = connected(&server.endpoint()).await.unwrap();
    first
        .rename_task(
            task.id(),
            name("Individual observation"),
            at + SignedDuration::from_secs(1),
        )
        .await
        .unwrap();
    let dto = second.read_task(task.id()).await.unwrap();
    assert_eq!(dto.task.name, "Individual observation");
    assert_eq!(
        second.tasks(TaskOrdering::RecentlyCreated)[0]
            .task
            .name()
            .as_str(),
        "Catalog observation"
    );
    assert_eq!(
        second.task(task.id()).unwrap().name().as_str(),
        "Individual observation"
    );
    first
        .rename_task(
            task.id(),
            name("Newest catalog"),
            at + SignedDuration::from_secs(2),
        )
        .await
        .unwrap();
    second.refresh_task_list().await.unwrap();
    assert_eq!(
        second.task(task.id()).unwrap().name().as_str(),
        "Newest catalog"
    );
    assert_eq!(
        second.tasks(TaskOrdering::RecentlyCreated)[0]
            .task
            .name()
            .as_str(),
        "Newest catalog"
    );
}

#[tokio::test]
async fn coherent_task_creation_recovers_the_original_id_after_failed_post_write_reads() {
    use std::sync::{
        Arc, Mutex,
        atomic::{AtomicBool, AtomicUsize, Ordering},
    };
    use tracker_protocol::{
        CreateTaskRequest, MutationDto, MutationResultDto, TaskDto, TaskListStateDto, TrackingDto,
    };
    let current = Arc::new(Mutex::new(Vec::<TaskDto>::new()));
    let coherent = Arc::new(AtomicBool::new(true));
    let writes = Arc::new(AtomicUsize::new(0));
    let command_current = current.clone();
    let command_coherent = coherent.clone();
    let command_writes = writes.clone();
    let server = StubServer::from_router(
        healthy_router()
            .route(
                "/v1/tasks",
                get({
                    let current = current.clone();
                    let coherent = coherent.clone();
                    move || {
                        let current = current.clone();
                        let coherent = coherent.clone();
                        async move {
                            (
                                if coherent.load(Ordering::SeqCst) {
                                    axum::http::StatusCode::OK
                                } else {
                                    axum::http::StatusCode::CONFLICT
                                },
                                Json(TaskListStateDto {
                                    tasks: current.lock().unwrap().clone(),
                                    active_worklog: None,
                                    projects: vec![],
                                }),
                            )
                        }
                    }
                })
                .post(move |Json(body): Json<CreateTaskRequest>| {
                    let current = command_current.clone();
                    let coherent = command_coherent.clone();
                    let writes = command_writes.clone();
                    async move {
                        writes.fetch_add(1, Ordering::SeqCst);
                        let task = TaskDto {
                            id: body.task_id,
                            name: body.name,
                            archived: false,
                            created_at: body.occurred_at,
                            updated_at: body.occurred_at,
                            latest_work_start: None,
                            project_id: None,
                        };
                        *current.lock().unwrap() = vec![task.clone()];
                        coherent.store(false, Ordering::SeqCst);
                        Json(MutationDto {
                            request_id: body.guard.request_id,
                            replayed: false,
                            result: MutationResultDto::Task(task),
                        })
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
            ),
    );
    let mut client = RemoteApplication::connect(&server.endpoint())
        .await
        .unwrap();
    client.refresh_task_list().await.unwrap();
    let at = Timestamp::from_second(1_800_000_000).unwrap();
    let created = client
        .create_task(name("Original creation"), at)
        .await
        .unwrap();
    assert_eq!(client.last_failure(), Some(RemoteFailureKind::Conflict));
    assert!(client.last_write_attempted());
    assert_eq!(writes.load(Ordering::SeqCst), 1);
    assert_eq!(client.task_observation(), Some(&[][..]));
    assert_eq!(
        client.tracking_observation(),
        Some(&tracker_domain::TrackingState::Idle)
    );
    let original = current.lock().unwrap()[0].clone();
    coherent.store(true, Ordering::SeqCst);
    client.refresh_task_list().await.unwrap();
    assert_eq!(created.id().to_string(), original.id);
    assert_eq!(created.created_at(), at);
    assert_eq!(created.name().as_str(), "Original creation");
    assert_eq!(
        client.task(created.id()).unwrap().name().as_str(),
        "Original creation"
    );
    assert_eq!(writes.load(Ordering::SeqCst), 1);
    assert_eq!(task_items(&client).len(), 1);
}
