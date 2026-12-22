//! Project reads and writes through a real `tt-server`.

use std::path::Path;
use std::{net::SocketAddr, sync::mpsc, thread};

use jiff::Timestamp;
use tempfile::TempDir;
use tokio::sync::oneshot;
use tracker_application::ApplicationError;
use tracker_domain::{Project, ProjectId, ProjectName, TaskName};
use tracker_remote::RemoteApplication;
use tracker_storage::SqliteRepository;

/// A server on a temporary database that holds one archived project.
struct Server {
    _directory: TempDir,
    address: SocketAddr,
    shutdown: Option<oneshot::Sender<()>>,
    thread: Option<thread::JoinHandle<()>>,
    archived: Project,
}

impl Server {
    fn start() -> Self {
        let directory = TempDir::new().unwrap();
        let database = directory.path().join("projects.sqlite3");
        let archived = Project::rehydrate(
            ProjectId::generate(),
            project_name("Initech"),
            true,
            at(1),
            at(2),
        )
        .unwrap();
        SqliteRepository::open(&database)
            .unwrap()
            .create_project(&archived)
            .unwrap();
        let (address, shutdown, thread) = launch(&database);
        Self {
            _directory: directory,
            address,
            shutdown: Some(shutdown),
            thread: Some(thread),
            archived,
        }
    }

    async fn client(&self) -> RemoteApplication {
        let mut client = RemoteApplication::connect(&format!("http://{}/", self.address))
            .await
            .unwrap();
        client.refresh_task_list().await.unwrap();
        client
    }
}

impl Drop for Server {
    fn drop(&mut self) {
        if let Some(shutdown) = self.shutdown.take() {
            let _ = shutdown.send(());
        }
        if let Some(thread) = self.thread.take() {
            thread.join().unwrap();
        }
    }
}

fn launch(database: &Path) -> (SocketAddr, oneshot::Sender<()>, thread::JoinHandle<()>) {
    let database = database.to_owned();
    let (address_tx, address_rx) = mpsc::channel();
    let (shutdown_tx, shutdown_rx) = oneshot::channel();
    let thread = thread::spawn(move || {
        let runtime = tokio::runtime::Builder::new_current_thread()
            .enable_all()
            .build()
            .unwrap();
        runtime.block_on(async move {
            let router = tracker_server::router_for_database(&database).unwrap();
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
    (address_rx.recv().unwrap(), shutdown_tx, thread)
}

fn at(seconds: i64) -> Timestamp {
    Timestamp::from_second(seconds).unwrap()
}

fn project_name(raw: &str) -> ProjectName {
    ProjectName::new(raw).unwrap()
}

fn names(client: &RemoteApplication) -> Vec<&str> {
    client
        .projects()
        .iter()
        .map(|project| project.name().as_str())
        .collect()
}

fn message(error: &ApplicationError) -> String {
    error.failure().message().to_owned()
}

#[tokio::test]
async fn projects_are_created_renamed_and_assigned_and_every_read_returns_them() {
    let server = Server::start();
    let mut client = server.client().await;
    assert_eq!(client.projects(), std::slice::from_ref(&server.archived));

    let globex = client
        .create_project(project_name("Globex"), at(10))
        .await
        .unwrap();
    assert_eq!(globex.name(), &project_name("Globex"));
    assert!(client.projects().contains(&globex));
    let renamed = client
        .rename_project(
            globex.id(),
            &project_name("Globex"),
            project_name("Globex Corp"),
            at(20),
        )
        .await
        .unwrap();
    assert_eq!(renamed.updated_at(), at(20));
    assert!(client.projects().contains(&renamed));

    let task = client
        .create_task_in_project(TaskName::new("Review").unwrap(), Some(globex.id()), at(30))
        .await
        .unwrap();
    assert_eq!(task.project_id(), Some(globex.id()));
    assert_eq!(
        client.task(task.id()).unwrap().project_id(),
        Some(globex.id())
    );
    let moved = client
        .move_task_to_project(task.id(), Some(globex.id()), None, at(40))
        .await
        .unwrap();
    assert_eq!(moved.project_id(), None);
    assert_eq!(moved.updated_at(), at(40));
    client
        .move_task_to_project(task.id(), None, Some(globex.id()), at(50))
        .await
        .unwrap();

    let mut other = server.client().await;
    assert_eq!(other.projects(), client.projects());
    let mut expected = vec!["Initech", "Globex Corp"];
    if globex.id() < server.archived.id() {
        expected.reverse();
    }
    assert_eq!(names(&other), expected);
    other
        .create_project(project_name("Acme"), at(60))
        .await
        .unwrap();
    client
        .refresh_task_list_with_totals(at(0), at(100), at(100))
        .await
        .unwrap();
    assert_eq!(client.projects(), other.projects());
    let mut third = RemoteApplication::connect(&format!("http://{}/", server.address))
        .await
        .unwrap();
    assert!(third.projects().is_empty());
    third.worklogs_in_range(at(0), at(100)).await.unwrap();
    assert_eq!(third.projects(), other.projects());
}

#[tokio::test]
async fn stale_and_refused_project_writes_change_nothing_and_reload_the_projects() {
    let server = Server::start();
    let mut client = server.client().await;
    let mut other = server.client().await;
    let globex = client
        .create_project(project_name("Globex"), at(10))
        .await
        .unwrap();
    let task = client
        .create_task_in_project(TaskName::new("Review").unwrap(), Some(globex.id()), at(20))
        .await
        .unwrap();
    other
        .rename_project(
            globex.id(),
            &project_name("Globex"),
            project_name("Globex Corp"),
            at(30),
        )
        .await
        .unwrap();

    let stale = client
        .rename_project(
            globex.id(),
            &project_name("Globex"),
            project_name("Acme"),
            at(40),
        )
        .await
        .unwrap_err();
    assert_eq!(message(&stale), "Project changed in another client");
    assert!(names(&client).contains(&"Globex Corp"));

    for name in ["GLOBEX CORP", "initech"] {
        let taken = client
            .create_project(project_name(name), at(50))
            .await
            .unwrap_err();
        assert_eq!(message(&taken), "Another project already has this name");
    }
    let stale_move = client
        .move_task_to_project(task.id(), None, None, at(60))
        .await
        .unwrap_err();
    assert_eq!(message(&stale_move), "Task changed in another client");
    let archived = client
        .move_task_to_project(
            task.id(),
            Some(globex.id()),
            Some(server.archived.id()),
            at(60),
        )
        .await
        .unwrap_err();
    assert_eq!(message(&archived), "Project is archived");
    let missing = client
        .create_task_in_project(
            TaskName::new("Other").unwrap(),
            Some(ProjectId::generate()),
            at(60),
        )
        .await
        .unwrap_err();
    assert_eq!(message(&missing), "Project not found");

    other.refresh_task_list().await.unwrap();
    assert_eq!(other.projects().len(), 2);
    assert_eq!(other.task_observation().unwrap().len(), 1);
    assert_eq!(
        other.task(task.id()).unwrap().project_id(),
        Some(globex.id())
    );
}
