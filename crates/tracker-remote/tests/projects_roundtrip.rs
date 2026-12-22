//! Project reads and writes through a real `tt-server`.

use std::sync::{Arc, Mutex, mpsc};
use std::{net::SocketAddr, thread};

use axum::response::IntoResponse;
use axum::routing::{get, patch};
use axum::{Json, Router};
use jiff::Timestamp;
use serde_json::{Value, json};
use tempfile::TempDir;
use tokio::sync::oneshot;
use tracker_application::{ApplicationError, ApplicationFailureSource};
use tracker_domain::{Project, ProjectId, ProjectName, TaskId, TaskName};
use tracker_protocol::VERSION;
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
        let (address, shutdown, thread) =
            launch(tracker_server::router_for_database(&database).unwrap());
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

fn launch(router: Router) -> (SocketAddr, oneshot::Sender<()>, thread::JoinHandle<()>) {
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
    (address_rx.recv().unwrap(), shutdown_tx, thread)
}

fn at(seconds: i64) -> Timestamp {
    Timestamp::from_second(seconds).unwrap()
}

fn wire(at: Timestamp) -> Value {
    json!(tracker_protocol::timestamp::format(at))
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

/// A stub server with one task and one project. It answers each write with
/// `reply(body)`, or with an unreadable reply for `None`, and records the
/// write bodies.
struct Stub {
    address: SocketAddr,
    _shutdown: oneshot::Sender<()>,
    list: Arc<Mutex<Value>>,
    bodies: Arc<Mutex<Vec<Value>>>,
}

impl Stub {
    fn start(
        task: &Value,
        project: &Value,
        reply: impl Fn(&Value, usize) -> Option<Value> + Send + Sync + 'static,
    ) -> Self {
        let list = json!({"tasks": [task], "active_worklog": null, "projects": [project]});
        let list = Arc::new(Mutex::new(list));
        let stored = list.clone();
        let bodies = Arc::new(Mutex::new(Vec::new()));
        let received = bodies.clone();
        let reply = Arc::new(reply);
        let write = move |Json(body): Json<Value>| {
            let received = received.clone();
            let reply = reply.clone();
            async move {
                let mut received = received.lock().unwrap();
                let result = reply(&body, received.len());
                received.push(body.clone());
                match result {
                    Some(result) => Json(json!({
                        "request_id": body["request_id"], "replayed": false, "result": result,
                    }))
                    .into_response(),
                    None => "lost reply".into_response(),
                }
            }
        };
        let router = Router::new()
            .route(
                "/v1/health",
                get(|| async { Json(json!({"status": "ok", "protocol_version": VERSION})) }),
            )
            .route(
                "/v1/tasks",
                get(move || async move { Json(stored.lock().unwrap().clone()) })
                    .post(write.clone()),
            )
            .route("/v1/tasks/{id}", patch(write.clone()))
            .route("/v1/projects", axum::routing::post(write.clone()))
            .route("/v1/projects/{id}", patch(write));
        let (address, shutdown, _) = launch(router);
        Self {
            address,
            _shutdown: shutdown,
            list,
            bodies,
        }
    }

    /// Adds a task to the served list.
    fn store_task(&self, task: Value) {
        self.list.lock().unwrap()["tasks"]
            .as_array_mut()
            .unwrap()
            .push(task);
    }

    async fn client(&self) -> RemoteApplication {
        let mut client = RemoteApplication::connect(&format!("http://{}/", self.address))
            .await
            .unwrap();
        client.refresh_task_list().await.unwrap();
        client
    }
}

fn task_json(id: &Value, name: &str, project_id: &Value, occurred_at: &Value) -> Value {
    json!({
        "id": id, "name": name, "archived": false, "project_id": project_id,
        "created_at": occurred_at, "updated_at": occurred_at, "latest_work_start": null,
    })
}

fn project_json(id: &Value, name: &str, occurred_at: &Value) -> Value {
    json!({
        "id": id, "name": name, "archived": false,
        "created_at": occurred_at, "updated_at": occurred_at,
    })
}

#[tokio::test]
async fn project_write_results_that_contradict_the_command_are_protocol_failures() {
    let task_id = TaskId::generate();
    let project_id = ProjectId::generate();
    let start = wire(at(1));
    let other_time = wire(at(99));
    // Every command first runs with an unaltered result, which must pass.
    for (command, altered) in [
        (
            "create project",
            vec![
                ("name", json!("Initech")),
                ("archived", json!(true)),
                ("created_at", start.clone()),
                ("updated_at", other_time.clone()),
            ],
        ),
        ("rename project", vec![("name", json!("Globex"))]),
        ("create task", vec![("project_id", Value::Null)]),
        ("move task", vec![("project_id", Value::Null)]),
    ] {
        let unaltered = std::iter::once(None);
        for altered in unaltered.chain(altered.into_iter().map(Some)) {
            let context = format!("{command}: {altered:?}");
            let task = task_json(
                &json!(task_id.to_string()),
                "Planning",
                &Value::Null,
                &start,
            );
            let project = project_json(&json!(project_id.to_string()), "Globex", &start);
            let (stored_task, stored_project) = (task.clone(), project.clone());
            let field = altered.clone();
            let server = Stub::start(&task, &project, move |body, _| {
                let name = body["name"].as_str().unwrap_or_default();
                let (kind, mut value) = match command {
                    "create project" => (
                        "project",
                        project_json(&body["project_id"], name, &body["occurred_at"]),
                    ),
                    "rename project" => {
                        let mut project = stored_project.clone();
                        project["name"] = json!(name);
                        ("project", project)
                    }
                    "create task" => (
                        "task",
                        task_json(
                            &body["task_id"],
                            name,
                            &body["project_id"],
                            &body["occurred_at"],
                        ),
                    ),
                    _ => {
                        let mut task = stored_task.clone();
                        task["project_id"] = body["project_id"].clone();
                        ("task", task)
                    }
                };
                if let Some((field, other)) = &field {
                    value[*field] = other.clone();
                }
                Some(json!({"kind": kind, "value": value}))
            });
            let mut client = server.client().await;
            let result = match command {
                "create project" => client
                    .create_project(project_name("Umbrella"), at(10))
                    .await
                    .map(|_| ()),
                "rename project" => client
                    .rename_project(
                        project_id,
                        &project_name("Globex"),
                        project_name("Umbrella"),
                        at(10),
                    )
                    .await
                    .map(|_| ()),
                "create task" => client
                    .create_task_in_project(
                        TaskName::new("Research").unwrap(),
                        Some(project_id),
                        at(10),
                    )
                    .await
                    .map(|_| ()),
                _ => client
                    .move_task_to_project(task_id, None, Some(project_id), at(10))
                    .await
                    .map(|_| ()),
            };
            assert_eq!(server.bodies.lock().unwrap().len(), 1, "{context}");
            assert_eq!(
                result.err().map(|error| error.failure().source()),
                altered.map(|_| ApplicationFailureSource::RemoteProtocol),
                "{context}"
            );
        }
    }
}

/// A stub that loses the reply to the first write and confirms later
/// task creations.
fn server_that_loses_the_first_reply(project_id: ProjectId) -> Stub {
    let start = wire(at(1));
    Stub::start(
        &task_json(
            &json!(TaskId::generate().to_string()),
            "Planning",
            &Value::Null,
            &start,
        ),
        &project_json(&json!(project_id.to_string()), "Globex", &start),
        |body, earlier_writes| {
            (earlier_writes > 0).then(|| {
                let name = body["name"].as_str().unwrap();
                json!({"kind": "task", "value": task_json(
                    &body["task_id"], name, &body["project_id"], &body["occurred_at"],
                )})
            })
        },
    )
}

#[tokio::test]
async fn a_task_creation_with_a_lost_reply_is_resent_only_for_the_same_project() {
    let project_id = ProjectId::generate();
    let server = server_that_loses_the_first_reply(project_id);
    let mut client = server.client().await;
    let research = || TaskName::new("Research").unwrap();
    client
        .create_task_in_project(research(), Some(project_id), at(10))
        .await
        .unwrap_err();
    let refused = client
        .create_task_in_project(research(), None, at(11))
        .await
        .unwrap_err();
    assert_eq!(
        message(&refused),
        "Recover the pending task creation before creating another task"
    );
    assert_eq!(server.bodies.lock().unwrap().len(), 1);
    let task = client
        .create_task_in_project(research(), Some(project_id), at(12))
        .await
        .unwrap();
    assert_eq!(task.project_id(), Some(project_id));
    let bodies = server.bodies.lock().unwrap();
    assert_eq!(bodies.len(), 2);
    assert_eq!(bodies[0], bodies[1]);
}

#[tokio::test]
async fn a_creation_that_reached_the_server_does_not_block_another_one() {
    let project_id = ProjectId::generate();
    let server = server_that_loses_the_first_reply(project_id);
    let mut client = server.client().await;
    let research = || TaskName::new("Research").unwrap();
    client
        .create_task_in_project(research(), Some(project_id), at(10))
        .await
        .unwrap_err();
    let first = server.bodies.lock().unwrap()[0].clone();
    server.store_task(task_json(
        &first["task_id"],
        "Research",
        &first["project_id"],
        &first["occurred_at"],
    ));
    let task = client
        .create_task_in_project(research(), None, at(11))
        .await
        .unwrap();
    assert_eq!(task.project_id(), None);
    assert_ne!(json!(task.id().to_string()), first["task_id"]);
    assert_eq!(server.bodies.lock().unwrap().len(), 2);
}
