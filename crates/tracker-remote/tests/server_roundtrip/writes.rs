use axum::{
    Json,
    routing::{get, patch},
};
use jiff::{SignedDuration, Timestamp};
use tracker_application::{ClearActiveTaskOutcome, SetActiveTaskOutcome, TaskOrdering};
use tracker_domain::{WorklogId, WorklogTimes};
use tracker_remote::RemoteApplication;

use crate::support::{StubServer, TestServer, connected, healthy_router, name, task_worklog, wire};

#[tokio::test]
async fn remote_client_round_trips_every_application_operation() {
    fn assert_send<T: Send>() {}
    assert_send::<RemoteApplication>();

    let server = TestServer::start();
    let mut client = connected(&server.endpoint()).await.unwrap();
    let at = Timestamp::from_second(1_800_000_000).unwrap();
    let first = client.create_task(name("First project"), at).await.unwrap();
    let second = client
        .create_task(name("Second project"), at + SignedDuration::from_secs(1))
        .await
        .unwrap();
    let renamed = client
        .rename_task(
            first.id(),
            name("Renamed project"),
            at + SignedDuration::from_secs(2),
        )
        .await
        .unwrap();
    assert_eq!(renamed.name().as_str(), "Renamed project");
    assert_eq!(
        client.task(first.id()).unwrap().name().as_str(),
        "Renamed project"
    );

    let candidates = client.move_candidates(first.id(), "Second");
    assert_eq!(candidates.len(), 1);
    assert_eq!(candidates[0].id, second.id());
    assert_eq!(client.search_active_tasks("Second"), [second.id()]);

    let started = match client
        .set_active_task(first.id(), at + SignedDuration::from_secs(3))
        .await
        .unwrap()
    {
        SetActiveTaskOutcome::Started { worklog } => worklog,
        other => panic!("expected started worklog, got {other:?}"),
    };
    assert!(matches!(
        client
            .set_active_task(first.id(), at + SignedDuration::from_secs(4))
            .await
            .unwrap(),
        SetActiveTaskOutcome::AlreadyActive { .. }
    ));
    let switched = client
        .set_active_task(second.id(), at + SignedDuration::from_secs(10))
        .await
        .unwrap();
    let second_active = match switched {
        SetActiveTaskOutcome::Switched {
            stopped,
            started: next,
        } => {
            assert_eq!(stopped.id(), started.id());
            next
        }
        other => panic!("expected switched worklogs, got {other:?}"),
    };
    assert!(matches!(
        client
            .clear_active_task(second_active.id(), at + SignedDuration::from_secs(20))
            .await
            .unwrap(),
        ClearActiveTaskOutcome::Stopped { .. }
    ));
    assert!(matches!(
        client.current_tracking(),
        tracker_domain::TrackingState::Idle
    ));

    let page = client.worklogs_for_task(first.id(), None).await.unwrap();
    assert_eq!(page.worklogs.len(), 1);
    assert_eq!(page.worklogs[0].id(), started.id());
    let all = client.all_worklogs(None).await.unwrap();
    assert!(
        all.worklogs
            .iter()
            .any(|worklog| worklog.id() == second_active.id())
    );
    let report = client
        .task_totals(
            at,
            at + SignedDuration::from_secs(30),
            at + SignedDuration::from_secs(30),
        )
        .await
        .unwrap();
    assert_eq!(report.total_us, 17_000_000);

    let original = page.worklogs[0].times();
    let invalid = client
        .correct_worklog(
            started.id(),
            original,
            WorklogTimes::new(
                at + SignedDuration::from_secs(12),
                Some(at + SignedDuration::from_secs(11)),
            ),
            at + SignedDuration::from_secs(21),
        )
        .await
        .unwrap_err();
    assert_eq!(
        invalid.failure().message(),
        "corrected worklog end must not precede its start"
    );
    let corrected = client
        .correct_worklog(
            started.id(),
            original,
            WorklogTimes::new(
                at + SignedDuration::from_secs(4),
                Some(at + SignedDuration::from_secs(9)),
            ),
            at + SignedDuration::from_secs(21),
        )
        .await
        .unwrap();
    let moved = client
        .move_worklog(corrected.id(), first.id(), corrected.times(), second.id())
        .await
        .unwrap();
    assert_eq!(moved.task_id(), second.id());
    let deleted = client
        .delete_completed_worklog(moved.id(), second.id(), moved.times())
        .await
        .unwrap();
    assert_eq!(deleted.id(), started.id());
    assert!(
        task_worklog(&mut client, second.id(), deleted.id())
            .await
            .is_none()
    );
    assert!(
        client
            .worklogs_for_task(first.id(), None)
            .await
            .unwrap()
            .worklogs
            .is_empty()
    );

    client
        .archive_task(first.id(), at + SignedDuration::from_secs(22))
        .await
        .unwrap();
    assert!(client.task(first.id()).unwrap().is_archived());
    let archived = client
        .set_active_task(first.id(), at + SignedDuration::from_secs(23))
        .await
        .unwrap_err();
    assert_eq!(
        archived.failure().message(),
        format!("task {} is archived", first.id())
    );
    client
        .unarchive_task(first.id(), at + SignedDuration::from_secs(23))
        .await
        .unwrap();
    assert!(!client.task(first.id()).unwrap().is_archived());
    assert!(
        client
            .tasks(TaskOrdering::RecentlyWorked)
            .iter()
            .any(|item| item.task.id() == first.id())
    );
}

/// Another client's write to an unrelated task between this client's read and write does not reject it.
#[tokio::test]
async fn unrelated_writes_by_another_client_do_not_reject_commands() {
    let server = TestServer::start();
    let mut client = connected(&server.endpoint()).await.unwrap();
    let mut other = connected(&server.endpoint()).await.unwrap();
    let at = Timestamp::from_second(1_800_000_000).unwrap();
    let mut step = 0;
    let mut next_at = || {
        step += 1;
        at + SignedDuration::from_secs(step)
    };
    let task = client
        .create_task(name("Reviewed task"), next_at())
        .await
        .unwrap();
    let destination = client
        .create_task(name("Destination task"), next_at())
        .await
        .unwrap();
    async fn interfere(other: &mut RemoteApplication, at: Timestamp) {
        other.create_task(name("Unrelated task"), at).await.unwrap();
    }

    interfere(&mut other, next_at()).await;
    let renamed = client
        .rename_task(task.id(), name("Renamed task"), next_at())
        .await
        .unwrap();
    assert_eq!(renamed.name().as_str(), "Renamed task");

    interfere(&mut other, next_at()).await;
    let started = match client.set_active_task(task.id(), next_at()).await.unwrap() {
        SetActiveTaskOutcome::Started { worklog } => worklog,
        _ => panic!("expected start"),
    };

    interfere(&mut other, next_at()).await;
    let switched_at = next_at();
    let (stopped, running) = match client
        .set_active_task_with_expected_active(destination.id(), Some(started.id()), switched_at)
        .await
        .unwrap()
    {
        SetActiveTaskOutcome::Switched { stopped, started } => (stopped, started),
        _ => panic!("expected switch"),
    };
    assert_eq!(stopped.id(), started.id());

    interfere(&mut other, next_at()).await;
    let cleared_at = next_at();
    assert!(matches!(
        client
            .clear_active_task(running.id(), cleared_at)
            .await
            .unwrap(),
        ClearActiveTaskOutcome::Stopped { .. }
    ));

    interfere(&mut other, next_at()).await;
    let replacement = WorklogTimes::new(
        stopped.start() + SignedDuration::from_millis(500),
        stopped.end(),
    );
    let corrected = client
        .correct_worklog(stopped.id(), stopped.times(), replacement, next_at())
        .await
        .unwrap();
    assert_eq!(corrected.start(), replacement.start());

    interfere(&mut other, next_at()).await;
    let moved = client
        .move_worklog(stopped.id(), task.id(), corrected.times(), destination.id())
        .await
        .unwrap();
    assert_eq!(moved.task_id(), destination.id());

    interfere(&mut other, next_at()).await;
    let deleted = client
        .delete_completed_worklog(stopped.id(), destination.id(), moved.times())
        .await
        .unwrap();
    assert_eq!(deleted.id(), stopped.id());

    interfere(&mut other, next_at()).await;
    assert!(
        client
            .archive_task(task.id(), next_at())
            .await
            .unwrap()
            .is_archived()
    );

    interfere(&mut other, next_at()).await;
    assert!(
        !client
            .unarchive_task(task.id(), next_at())
            .await
            .unwrap()
            .is_archived()
    );
}

fn command_receipt_server(
    tasks: Vec<tracker_protocol::TaskDto>,
    active: Option<tracker_protocol::WorklogDto>,
    invalid_receipt_field: Option<&'static str>,
    result: impl Fn(serde_json::Value) -> serde_json::Value + Send + Sync + 'static,
) -> (
    StubServer,
    std::sync::Arc<std::sync::Mutex<Vec<axum::http::Method>>>,
) {
    use axum::extract::Path;
    use std::sync::{Arc, Mutex};
    use tracker_protocol::{TaskListStateDto, TaskResourceDto, TrackingDto};
    let result = Arc::new(result);
    let write = move |Json(body): Json<serde_json::Value>| {
        let result = result.clone();
        async move {
            let mut receipt = serde_json::json!({
                "request_id": body["request_id"],
                "replayed": false,
                "result": result(body),
            });
            if let Some(field) = invalid_receipt_field {
                receipt[field] = serde_json::json!("another-command");
            }
            Json(receipt)
        }
    };
    let individual_tasks = tasks.clone();
    let aggregate_tasks = tasks;
    let aggregate_active = active.clone();
    let router = healthy_router()
        .route(
            "/v1/tasks",
            get(move || {
                let dto = TaskListStateDto {
                    tasks: aggregate_tasks.clone(),
                    active_worklog: aggregate_active.clone(),
                    projects: vec![],
                };
                async move { Json(dto) }
            })
            .post(write.clone()),
        )
        .route(
            "/v1/tasks/{id}",
            get(move |Path(id): Path<String>| {
                let task = individual_tasks
                    .iter()
                    .find(|task| task.id == id)
                    .unwrap()
                    .clone();
                async move { Json(TaskResourceDto { task }) }
            })
            .patch(write.clone()),
        )
        .route(
            "/v1/tracking",
            get(move || {
                let active_worklog = active.clone();
                async move { Json(TrackingDto { active_worklog }) }
            })
            .put(write.clone()),
        )
        .route("/v1/worklogs/{id}", patch(write.clone()).delete(write));
    // Records resource request methods so tests can check that writes skip pre-write reads.
    let requests = Arc::new(Mutex::new(Vec::new()));
    let recorder = requests.clone();
    let router = router.layer(axum::middleware::from_fn(
        move |request: axum::extract::Request, next: axum::middleware::Next| {
            let recorder = recorder.clone();
            async move {
                if request.uri().path() != "/v1/health" {
                    recorder.lock().unwrap().push(request.method().clone());
                }
                next.run(request).await
            }
        },
    ));
    (StubServer::from_router(router), requests)
}

#[tokio::test]
async fn command_receipts_reject_results_that_contradict_the_command() {
    use serde_json::json;
    use tracker_protocol::{TaskDto, WorklogDto};
    #[derive(Clone, Copy, Debug)]
    enum Command {
        Create,
        Rename,
        Archive,
        Restore,
        Start,
        Switch,
        AlreadyActive,
        Stop,
        Move,
        Correct,
        Delete,
    }
    let at = Timestamp::from_second(1_800_000_000).unwrap();
    let source_id = tracker_domain::TaskId::generate();
    let target_id = tracker_domain::TaskId::generate();
    let worklog_id = WorklogId::generate();
    let other_id = tracker_domain::TaskId::generate().to_string();
    let commands = [
        (
            Command::Create,
            vec!["id", "name", "archived", "created_at", "updated_at"],
        ),
        (Command::Rename, vec!["id", "name"]),
        (Command::Archive, vec!["id", "archived"]),
        (Command::Restore, vec!["id", "archived"]),
        (Command::Start, vec!["id", "task_id", "start", "end"]),
        (
            Command::Switch,
            vec![
                "stopped.id",
                "stopped.end",
                "started.id",
                "started.task_id",
                "started.start",
                "started.end",
            ],
        ),
        (Command::AlreadyActive, vec!["id", "task_id", "end"]),
        (Command::Stop, vec!["id", "end"]),
        (Command::Move, vec!["id", "task_id", "start", "end"]),
        (Command::Correct, vec!["id", "start", "end"]),
        (Command::Delete, vec!["id", "task_id", "start", "end"]),
    ];
    for (command, fields) in commands {
        for field in fields.into_iter().chain(["receipt.request_id"]) {
            let source = TaskDto {
                id: source_id.to_string(),
                name: "Source task".into(),
                archived: matches!(command, Command::Restore),
                created_at: at,
                updated_at: at,
                latest_work_start: None,
                project_id: None,
            };
            let target = TaskDto {
                id: target_id.to_string(),
                name: "Target task".into(),
                archived: false,
                ..source.clone()
            };
            let running = matches!(
                command,
                Command::Switch | Command::AlreadyActive | Command::Stop
            );
            let original = WorklogDto {
                id: worklog_id.to_string(),
                task_id: source_id.to_string(),
                start: at,
                end: (!running).then_some(at + SignedDuration::from_secs(10)),
            };
            let original_for_receipt = original.clone();
            let source_for_receipt = source.clone();
            let other_id = other_id.clone();
            let (server, requests) = command_receipt_server(
                vec![source, target],
                running.then_some(original.clone()),
                field.strip_prefix("receipt."),
                move |body| {
                    let mut value = match command {
                        Command::Create => json!({
                            "id": body["task_id"], "name": body["name"], "archived": false,
                            "created_at": body["occurred_at"], "updated_at": body["occurred_at"], "latest_work_start": null,
                        }),
                        Command::Rename | Command::Archive | Command::Restore => {
                            let mut value = serde_json::to_value(&source_for_receipt).unwrap();
                            match command {
                                Command::Rename => value["name"] = body["name"].clone(),
                                Command::Archive => value["archived"] = json!(true),
                                Command::Restore => value["archived"] = json!(false),
                                _ => unreachable!(),
                            }
                            value
                        }
                        Command::Start => {
                            json!({"id":body["worklog_id"], "task_id":body["task_id"], "start":body["occurred_at"], "end":null})
                        }
                        Command::Switch => {
                            let mut stopped = serde_json::to_value(&original_for_receipt).unwrap();
                            stopped["end"] = body["occurred_at"].clone();
                            json!({"stopped":stopped,"started":{"id":body["worklog_id"],"task_id":body["task_id"],"start":body["occurred_at"],"end":null}})
                        }
                        Command::AlreadyActive | Command::Delete => {
                            serde_json::to_value(&original_for_receipt).unwrap()
                        }
                        Command::Stop => {
                            let mut value = serde_json::to_value(&original_for_receipt).unwrap();
                            value["end"] = body["occurred_at"].clone();
                            value
                        }
                        Command::Move => {
                            let mut value = serde_json::to_value(&original_for_receipt).unwrap();
                            value["task_id"] = body["destination_task_id"].clone();
                            value
                        }
                        Command::Correct => {
                            let mut value = serde_json::to_value(&original_for_receipt).unwrap();
                            value["start"] = body["replacement_start"].clone();
                            value["end"] = body["replacement_end"].clone();
                            value
                        }
                    };
                    let kind = match command {
                        Command::Create | Command::Rename | Command::Archive | Command::Restore => {
                            "task"
                        }
                        Command::Switch => "tracking_switched",
                        Command::AlreadyActive => "tracking_already_active",
                        _ => "worklog",
                    };
                    if field.starts_with("receipt.") {
                        return json!({"kind":kind,"value":value});
                    }
                    let mut parts = field.split('.');
                    let first = parts.next().unwrap();
                    let altered = if let Some(second) = parts.next() {
                        &mut value[first][second]
                    } else {
                        &mut value[first]
                    };
                    *altered = match field.rsplit('.').next().unwrap() {
                        "id" | "task_id" => json!(other_id),
                        "name" => json!("Contradictory name"),
                        "archived" => json!(!altered.as_bool().unwrap()),
                        "created_at" => wire(at - SignedDuration::from_secs(1)),
                        "updated_at" => wire(at + SignedDuration::from_secs(21)),
                        "start" => {
                            let old = tracker_protocol::timestamp::parse(altered.as_str().unwrap())
                                .unwrap();
                            wire(old + SignedDuration::from_secs(1))
                        }
                        "end" => {
                            if altered.is_null() {
                                wire(at + SignedDuration::from_secs(21))
                            } else {
                                let old =
                                    tracker_protocol::timestamp::parse(altered.as_str().unwrap())
                                        .unwrap();
                                wire(old + SignedDuration::from_secs(1))
                            }
                        }
                        _ => unreachable!(),
                    };
                    json!({"kind":kind,"value":value})
                },
            );
            let mut client = connected(&server.endpoint()).await.unwrap();
            let reads_before_command = requests.lock().unwrap().len();
            let expected = WorklogTimes::new(at, Some(at + SignedDuration::from_secs(10)));
            let write_at = at + SignedDuration::from_secs(20);
            let error = match command {
                Command::Create => client
                    .create_task(name("Created task"), write_at)
                    .await
                    .map(|_| ()),
                Command::Rename => client
                    .rename_task(source_id, name("Renamed task"), write_at)
                    .await
                    .map(|_| ()),
                Command::Archive => client.archive_task(source_id, write_at).await.map(|_| ()),
                Command::Restore => client.unarchive_task(source_id, write_at).await.map(|_| ()),
                Command::Start | Command::Switch => client
                    .set_active_task(target_id, write_at)
                    .await
                    .map(|_| ()),
                Command::AlreadyActive => client
                    .set_active_task(source_id, write_at)
                    .await
                    .map(|_| ()),
                Command::Stop => client
                    .clear_active_task(worklog_id, write_at)
                    .await
                    .map(|_| ()),
                Command::Move => client
                    .move_worklog(worklog_id, source_id, expected, target_id)
                    .await
                    .map(|_| ()),
                Command::Correct => client
                    .correct_worklog(
                        worklog_id,
                        expected,
                        WorklogTimes::new(
                            at + SignedDuration::from_secs(1),
                            Some(at + SignedDuration::from_secs(9)),
                        ),
                        write_at,
                    )
                    .await
                    .map(|_| ()),
                Command::Delete => client
                    .delete_completed_worklog(worklog_id, source_id, expected)
                    .await
                    .map(|_| ()),
            }
            .expect_err(&format!("{command:?} receipt changed {field}"));
            assert!(client.last_write_attempted(), "{command:?} {field}");
            assert_ne!(
                requests.lock().unwrap()[reads_before_command],
                axum::http::Method::GET,
                "{command:?} {field}"
            );
            assert_eq!(
                error.failure().source(),
                tracker_application::ApplicationFailureSource::RemoteProtocol,
                "{command:?} {field}"
            );
            assert_eq!(client.task_observation().map(<[_]>::len), Some(2));
            assert!(client.tracking_observation().is_some());
        }
    }
}
