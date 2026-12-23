use std::net::SocketAddr;
use std::sync::mpsc;
use std::thread;

use clap::Parser;
use jiff::tz::TimeZone;
use jiff::{SignedDuration, Timestamp};
use serde_json::Value;
use tokio::sync::oneshot;

use crate::{Cli, run};

pub(super) struct Server {
    _directory: tempfile::TempDir,
    endpoint: String,
    stop: Option<oneshot::Sender<()>>,
    thread: Option<thread::JoinHandle<()>>,
}

impl Server {
    pub(super) fn start() -> Self {
        let directory = tempfile::tempdir().unwrap();
        let database = directory.path().join("server.db");
        let (address_tx, address_rx) = mpsc::channel();
        let (stop, stopped) = oneshot::channel();
        let thread = thread::spawn(move || {
            let runtime = tokio::runtime::Runtime::new().unwrap();
            runtime.block_on(async move {
                let app = tracker_server::router_for_database(&database).unwrap();
                let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
                address_tx.send(listener.local_addr().unwrap()).unwrap();
                axum::serve(listener, app)
                    .with_graceful_shutdown(async {
                        let _ = stopped.await;
                    })
                    .await
                    .unwrap();
            });
        });
        let address: SocketAddr = address_rx.recv().unwrap();
        Self {
            _directory: directory,
            endpoint: format!("http://{address}"),
            stop: Some(stop),
            thread: Some(thread),
        }
    }

    pub(super) fn command(&self, at: &str, arguments: &[&str]) -> Result<Value, crate::CliError> {
        let cli = Cli::try_parse_from(
            ["tt-cli", "--server", self.endpoint.as_str(), "--at", at]
                .into_iter()
                .chain(arguments.iter().copied()),
        )
        .unwrap();
        tokio::runtime::Runtime::new().unwrap().block_on(run(cli))
    }
}

impl Drop for Server {
    fn drop(&mut self) {
        let _ = self.stop.take().unwrap().send(());
        self.thread.take().unwrap().join().unwrap();
    }
}

#[test]
fn remote_commands_use_the_server_and_preserve_guards_and_committed_values() {
    let server = Server::start();
    let now = Timestamp::now();
    let t0 = tracker_protocol::timestamp::format_with_offset(now - SignedDuration::from_hours(3));
    let t1 = tracker_protocol::timestamp::format_with_offset(now - SignedDuration::from_hours(2));
    let t2 = tracker_protocol::timestamp::format_with_offset(now - SignedDuration::from_hours(1));
    let t3 = tracker_protocol::timestamp::format_with_offset(now);
    assert_eq!(
        server.command(&t0, &["tasks", "list"]).unwrap()["tasks"],
        serde_json::json!([])
    );
    let first = server.command(&t0, &["tasks", "create", "First"]).unwrap();
    let second = server.command(&t0, &["tasks", "create", "Second"]).unwrap();
    let first_id = first["id"].as_str().unwrap();
    let second_id = second["id"].as_str().unwrap();
    assert_eq!(
        server.command(&t0, &["tasks", "get", first_id]).unwrap(),
        first
    );
    assert_eq!(
        server
            .command(&t0, &["tasks", "rename", first_id, "First renamed"])
            .unwrap()["name"],
        "First renamed"
    );
    assert_eq!(
        server
            .command(&t0, &["tasks", "list", "--search", "frn"])
            .unwrap()["tasks"][0]["task"]["id"],
        first_id
    );
    let started = server
        .command(&t1, &["tracking", "start", first_id])
        .unwrap();
    let id = started["worklog"]["id"].as_str().unwrap();
    assert_eq!(
        server
            .command(&t1, &["tracking", "start", first_id])
            .unwrap()["outcome"],
        "already_active"
    );
    assert_eq!(
        server.command(&t2, &["tracking", "status"]).unwrap()["active_worklog"]["id"],
        id
    );
    server
        .command(&t2, &["tracking", "stop", "--expected-active", id])
        .unwrap();
    let worklog = server
        .command(&t3, &["worklogs", "list", "--task", first_id])
        .unwrap()["worklogs"][0]
        .clone();
    let start = worklog["start"].as_str().unwrap();
    let end = worklog["end"].as_str().unwrap();
    let corrected = server
        .command(
            &t3,
            &[
                "worklogs",
                "correct",
                id,
                "--expected-start",
                start,
                "--expected-end",
                end,
                "--start",
                &t0,
            ],
        )
        .unwrap();
    assert_eq!(corrected["end"], end);
    assert_eq!(
        server
            .command(
                &t3,
                &[
                    "worklogs",
                    "move",
                    id,
                    second_id,
                    "--expected-task",
                    first_id,
                    "--expected-start",
                    start,
                    "--expected-end",
                    end
                ]
            )
            .unwrap_err()
            .code,
        "worklog_changed"
    );
    let start = corrected["start"].as_str().unwrap();
    let moved = server
        .command(
            &t3,
            &[
                "worklogs",
                "move",
                id,
                second_id,
                "--expected-task",
                first_id,
                "--expected-start",
                start,
                "--expected-end",
                end,
            ],
        )
        .unwrap();
    assert_eq!(moved["task_id"], second_id);
    let report = server
        .command(
            &t3,
            &["reports", "--start", &t0, "--end", &t3, "--timezone", "UTC"],
        )
        .unwrap();
    assert_eq!(report["rows"][0]["task"]["id"], second_id);
    assert!(report["total_us"].as_i64().unwrap() > 0);
    assert_eq!(
        server.command(&t3, &["worklogs", "list"]).unwrap()["worklogs"][0],
        moved
    );
    assert_eq!(
        server
            .command(
                &t3,
                &[
                    "worklogs",
                    "delete",
                    id,
                    "--expected-task",
                    second_id,
                    "--expected-start",
                    start,
                    "--expected-end",
                    end,
                    "--yes"
                ]
            )
            .unwrap()["deleted"],
        moved
    );
    assert_eq!(
        server
            .command(&t3, &["tasks", "archive", second_id])
            .unwrap()["archived"],
        true
    );
    assert_eq!(
        server
            .command(&t3, &["tasks", "restore", second_id])
            .unwrap()["archived"],
        false
    );
    let dormant_at =
        tracker_protocol::timestamp::format_with_offset(now - SignedDuration::from_hours(24 * 20));
    let dormant = server
        .command(&dormant_at, &["tasks", "create", "Dormant"])
        .unwrap();
    let preview = server.command(&t3, &["tasks", "preview-inactive"]).unwrap();
    assert_eq!(preview["count"], 1);
    assert_eq!(preview["tasks"], serde_json::json!([dormant]));
    assert_eq!(
        server
            .command(
                &t3,
                &[
                    "tasks",
                    "archive-inactive",
                    "--preview",
                    &preview["preview"].to_string(),
                    "--yes"
                ]
            )
            .unwrap()["archived_count"],
        1
    );
}

#[test]
fn remote_rename_and_archive_act_on_a_task_another_client_renamed() {
    let server = Server::start();
    let at = tracker_protocol::timestamp::format_with_offset(Timestamp::now());
    let created = server
        .command(&at, &["tasks", "create", "Original"])
        .unwrap();
    let id = created["id"].as_str().unwrap();
    server
        .command(&at, &["tasks", "rename", id, "Renamed elsewhere"])
        .unwrap();

    let renamed = server
        .command(&at, &["tasks", "rename", id, "Renamed here"])
        .unwrap();
    let archived = server.command(&at, &["tasks", "archive", id]).unwrap();

    assert_eq!(renamed["name"], "Renamed here");
    assert_eq!(
        (&archived["name"], &archived["archived"]),
        (&renamed["name"], &serde_json::json!(true))
    );
    assert_eq!(
        server.command(&at, &["tasks", "get", id]).unwrap(),
        archived
    );
}

#[tokio::test]
async fn report_metadata_failure_keeps_the_existing_semantic_cli_error() {
    use crate::backend::Backend;
    use axum::Json;
    use axum::http::StatusCode;
    use axum::routing::get;
    use tracker_client::TrackerBackend;
    use tracker_protocol::{ErrorCode, ErrorDto, HealthDto, ReportDto, ReportRowDto};

    let start = Timestamp::from_second(100).unwrap();
    let end = Timestamp::from_second(300).unwrap();
    let now = Timestamp::from_second(200).unwrap();
    let task_id = tracker_domain::TaskId::generate();
    let router = axum::Router::new()
        .route(
            "/v1/health",
            get(|| async {
                Json(HealthDto {
                    status: "ok".to_owned(),
                    protocol_version: tracker_protocol::VERSION,
                })
            }),
        )
        .route(
            "/v1/reports/task-totals",
            get(move || async move {
                Json(ReportDto {
                    start,
                    end,
                    now,
                    rows: vec![ReportRowDto {
                        task_id: task_id.to_string(),
                        duration_us: 60_000_000,
                    }],
                    total_us: 60_000_000,
                })
            }),
        )
        .route(
            "/v1/tasks/{id}",
            get(|| async {
                (
                    StatusCode::NOT_FOUND,
                    Json(ErrorDto {
                        code: ErrorCode::NotFound,
                        message: "Report task was not found".to_owned(),
                    }),
                )
            }),
        );
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let endpoint = format!("http://{}", listener.local_addr().unwrap());
    let server = tokio::spawn(async move {
        axum::serve(listener, router).await.unwrap();
    });
    let application = tracker_remote::RemoteApplication::connect(&endpoint)
        .await
        .unwrap();
    let mut backend = Backend {
        identity: endpoint,
        kind: TrackerBackend::Remote(Box::new(application)),
    };
    let range = crate::reports::Range {
        start,
        end,
        timezone: TimeZone::UTC,
    };
    let error = crate::reports::execute(&mut backend, range, now)
        .await
        .unwrap_err();
    server.abort();
    assert_eq!(error.code, "operation_failed");
    assert_eq!(error.exit_code, 3);
    assert_eq!(error.message, "Report task was not found");
}

#[test]
fn server_mode_notes_use_the_server_and_report_a_changed_note() {
    let server = Server::start();
    let at = "2026-01-01T12:00:00Z";
    let task = server.command(at, &["tasks", "create", "Review"]).unwrap();
    let id = task["id"].as_str().unwrap();
    let day = ["--date", "2026-01-01", "--timezone", "UTC"];
    let set = |text: &str, expected: Option<&str>| {
        let mut arguments = vec!["notes", "set", id, text];
        arguments.extend(day);
        if let Some(expected) = expected {
            arguments.extend(["--expected", expected]);
        }
        server.command(at, &arguments)
    };

    assert_eq!(set("Reviewed", None).unwrap()["text"], "Reviewed");
    assert_eq!(
        set("Mine", Some("Old")).unwrap_err().code,
        "daily_note_changed"
    );
    let mut get = vec!["notes", "get"];
    get.extend(day);
    assert_eq!(
        server.command(at, &get).unwrap()["notes"][0]["text"],
        "Reviewed"
    );
}
