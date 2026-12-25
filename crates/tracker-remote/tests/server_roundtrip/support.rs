use axum::{Json, Router, routing::get};
use std::{net::SocketAddr, path::PathBuf, sync::mpsc, thread};
use tempfile::TempDir;
use tokio::sync::oneshot;
use tracker_domain::{TaskName, WorklogId};
use tracker_protocol::{HealthDto, VERSION};
use tracker_remote::RemoteApplication;

pub(crate) struct TestServer {
    _directory: TempDir,
    address: SocketAddr,
    shutdown: Option<oneshot::Sender<()>>,
    thread: Option<thread::JoinHandle<()>>,
}

impl TestServer {
    pub(crate) fn start() -> Self {
        let directory = TempDir::new().unwrap();
        let database = directory.path().join("remote.sqlite3");
        let (address, shutdown, thread) = Self::launch(database, "127.0.0.1:0".parse().unwrap());
        Self {
            _directory: directory,
            address,
            shutdown: Some(shutdown),
            thread: Some(thread),
        }
    }

    fn launch(
        database: PathBuf,
        bind: SocketAddr,
    ) -> (SocketAddr, oneshot::Sender<()>, thread::JoinHandle<()>) {
        let (address_tx, address_rx) = mpsc::channel();
        let (shutdown_tx, shutdown_rx) = oneshot::channel();
        let thread = thread::spawn(move || {
            let runtime = tokio::runtime::Builder::new_current_thread()
                .enable_all()
                .build()
                .unwrap();
            runtime.block_on(async move {
                let router = tracker_server::router_for_database(&database).unwrap();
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
        let address = address_rx.recv().unwrap();
        (address, shutdown_tx, thread)
    }

    pub(crate) fn endpoint(&self) -> String {
        format!("http://{}/", self.address)
    }

    pub(crate) fn stop(&mut self) {
        if let Some(shutdown) = self.shutdown.take() {
            let _ = shutdown.send(());
        }
        if let Some(thread) = self.thread.take() {
            thread.join().unwrap();
        }
    }

    pub(crate) fn restart(&mut self) {
        self.stop();
        let database = self._directory.path().join("remote.sqlite3");
        let (address, shutdown, thread) = Self::launch(database, self.address);
        self.address = address;
        self.shutdown = Some(shutdown);
        self.thread = Some(thread);
    }
}

impl Drop for TestServer {
    fn drop(&mut self) {
        self.stop();
    }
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
        let (address_tx, address_rx) = mpsc::channel();
        let (shutdown_tx, shutdown_rx) = oneshot::channel();
        let thread = thread::spawn(move || {
            let runtime = tokio::runtime::Builder::new_current_thread()
                .enable_all()
                .build()
                .unwrap();
            runtime.block_on(async move {
                let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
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
}

impl Drop for StubServer {
    fn drop(&mut self) {
        if let Some(shutdown) = self.shutdown.take() {
            let _ = shutdown.send(());
        }
        if let Some(thread) = self.thread.take() {
            thread.join().unwrap();
        }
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
    task_id: tracker_domain::TaskId,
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

pub(crate) fn wire(at: jiff::Timestamp) -> serde_json::Value {
    serde_json::Value::String(tracker_protocol::timestamp::format(at))
}
