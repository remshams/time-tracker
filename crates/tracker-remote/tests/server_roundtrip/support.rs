use axum::{Json, Router, routing::get};
use jiff::Timestamp;
use std::{net::SocketAddr, path::PathBuf, sync::mpsc, thread};
use tempfile::TempDir;
use tokio::sync::oneshot;
use tracker_application::SetActiveTaskOutcome;
use tracker_domain::{TaskId, TaskName, WorklogId};
use tracker_protocol::{HealthDto, VERSION};
use tracker_remote::RemoteApplication;

/// A `tt-server` on a temporary database.
pub(crate) struct TestServer {
    server: StubServer,
    directory: TempDir,
}

impl TestServer {
    pub(crate) fn start() -> Self {
        let directory = TempDir::new().unwrap();
        let router = tracker_server::router_for_database(&database_in(&directory)).unwrap();
        Self {
            server: StubServer::from_router(router),
            directory,
        }
    }

    pub(crate) fn database(&self) -> PathBuf {
        database_in(&self.directory)
    }

    pub(crate) fn endpoint(&self) -> String {
        self.server.endpoint()
    }

    pub(crate) fn stop(&mut self) {
        self.server.stop();
    }

    pub(crate) fn restart(&mut self) {
        self.stop();
        let router = tracker_server::router_for_database(&self.database()).unwrap();
        self.server = StubServer::launch(router, self.server.address);
    }
}

fn database_in(directory: &TempDir) -> PathBuf {
    directory.path().join("remote.sqlite3")
}

/// A stub router whose `/v1/health` reports the current protocol.
pub(crate) fn healthy_router() -> Router {
    Router::new().route(
        "/v1/health",
        get(|| async {
            Json(HealthDto {
                status: "ok".into(),
                protocol_version: VERSION,
            })
        }),
    )
}

/// Reads the task catalog, treating a catalog that has not loaded as empty.
pub(crate) fn task_items(client: &RemoteApplication) -> &[tracker_application::TaskListItem] {
    client.task_observation().unwrap_or(&[])
}

/// Serves a router on a loopback port. `TestServer` uses it for the router of `tt-server`.
pub(crate) struct StubServer {
    address: SocketAddr,
    shutdown: Option<oneshot::Sender<()>>,
    thread: Option<thread::JoinHandle<()>>,
}

impl StubServer {
    pub(crate) fn with_health(health: HealthDto) -> Self {
        let router = Router::new().route(
            "/v1/health",
            get(move || {
                let health = health.clone();
                async move { Json(health) }
            }),
        );
        Self::from_router(router)
    }

    pub(crate) fn from_router(router: Router) -> Self {
        Self::launch(router, "127.0.0.1:0".parse().unwrap())
    }

    fn launch(router: Router, bind: SocketAddr) -> Self {
        let (address_tx, address_rx) = mpsc::channel();
        let (shutdown_tx, shutdown_rx) = oneshot::channel();
        let thread = thread::spawn(move || {
            let runtime = tokio::runtime::Builder::new_current_thread()
                .enable_all()
                .build()
                .unwrap();
            runtime.block_on(async move {
                let listener = tokio::net::TcpListener::bind(bind).await.unwrap();
                address_tx.send(listener.local_addr().unwrap()).unwrap();
                axum::serve(listener, router)
                    .with_graceful_shutdown(async {
                        let _ = shutdown_rx.await;
                    })
                    .await
                    .unwrap();
            });
        });
        Self {
            address: address_rx.recv().unwrap(),
            shutdown: Some(shutdown_tx),
            thread: Some(thread),
        }
    }

    pub(crate) fn endpoint(&self) -> String {
        format!("http://{}/", self.address)
    }

    fn stop(&mut self) {
        if let Some(shutdown) = self.shutdown.take() {
            let _ = shutdown.send(());
        }
        if let Some(thread) = self.thread.take() {
            thread.join().unwrap();
        }
    }
}

impl Drop for StubServer {
    fn drop(&mut self) {
        self.stop();
    }
}

pub(crate) async fn connected(
    endpoint: &str,
) -> Result<RemoteApplication, tracker_remote::RemoteError> {
    let mut client = RemoteApplication::connect(endpoint).await?;
    client.refresh_task_list().await?;
    Ok(client)
}

pub(crate) fn name(raw: &str) -> TaskName {
    TaskName::new(raw).unwrap()
}

/// Starts a timer while none runs.
pub(crate) async fn start_timer(
    client: &mut RemoteApplication,
    task_id: TaskId,
    at: Timestamp,
) -> tracker_domain::Worklog {
    match client.set_active_task(task_id, at).await.unwrap() {
        SetActiveTaskOutcome::Started { worklog } => worklog,
        other => panic!("expected a started worklog, got {other:?}"),
    }
}

/// Returns the active worklog in the client's confirmed tracking state.
pub(crate) fn active_worklog(client: &RemoteApplication) -> Option<tracker_domain::Worklog> {
    match client.current_tracking() {
        tracker_domain::TrackingState::Idle => None,
        tracker_domain::TrackingState::Running { worklog } => Some(worklog.to_worklog()),
    }
}

/// Finds one worklog in the first history page of its task.
pub(crate) async fn task_worklog(
    client: &mut RemoteApplication,
    task_id: TaskId,
    id: WorklogId,
) -> Option<tracker_domain::Worklog> {
    client
        .worklogs_for_task(task_id, None)
        .await
        .unwrap()
        .worklogs
        .into_iter()
        .find(|worklog| worklog.id() == id)
}

pub(crate) fn with_json_resource(path: &str, response: serde_json::Value) -> StubServer {
    StubServer::from_router(healthy_router().route(
        path,
        get(move || {
            let response = response.clone();
            async move { Json(response) }
        }),
    ))
}

pub(crate) fn wire(at: Timestamp) -> serde_json::Value {
    serde_json::Value::String(tracker_protocol::timestamp::format(at))
}
