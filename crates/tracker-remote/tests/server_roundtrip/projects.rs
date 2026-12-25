use std::sync::{Arc, Mutex};

use axum::Json;
use axum::routing::{get, patch, post};
use jiff::Timestamp;
use serde_json::{Value, json};
use tracker_application::{ApplicationError, ApplicationFailureSource};
use tracker_domain::{Project, ProjectId, ProjectName, TaskId};
use tracker_remote::RemoteApplication;
use tracker_storage::SqliteRepository;

use crate::support::{StubServer, TestServer, connected, healthy_router, name, wire};

/// Stores an archived project directly in the database, because no route archives a project.
fn store_archived_project(server: &TestServer) -> Project {
    let archived = Project::rehydrate(
        ProjectId::generate(),
        project_name("Initech"),
        true,
        at(1),
        at(2),
    )
    .unwrap();
    SqliteRepository::open(server.database())
        .unwrap()
        .create_project(&archived)
        .unwrap();
    archived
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
    let server = TestServer::start();
    let archived_project = store_archived_project(&server);
    let mut client = connected(&server.endpoint()).await.unwrap();
    assert_eq!(client.projects(), std::slice::from_ref(&archived_project));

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
        .create_task_in_project(name("Review"), Some(globex.id()), at(30))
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

    let mut other = connected(&server.endpoint()).await.unwrap();
    assert_eq!(other.projects(), client.projects());
    let mut expected = vec!["Initech", "Globex Corp"];
    if globex.id() < archived_project.id() {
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
    let mut third = RemoteApplication::connect(&server.endpoint())
        .await
        .unwrap();
    assert!(third.projects().is_empty());
    third.worklogs_in_range(at(0), at(100)).await.unwrap();
    assert_eq!(third.projects(), other.projects());
}

#[tokio::test]
async fn stale_and_refused_project_writes_change_nothing_and_reload_the_projects() {
    let server = TestServer::start();
    let archived_project = store_archived_project(&server);
    let mut client = connected(&server.endpoint()).await.unwrap();
    let mut other = connected(&server.endpoint()).await.unwrap();
    let globex = client
        .create_project(project_name("Globex"), at(10))
        .await
        .unwrap();
    let task = client
        .create_task_in_project(name("Review"), Some(globex.id()), at(20))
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
            Some(archived_project.id()),
            at(60),
        )
        .await
        .unwrap_err();
    assert_eq!(message(&archived), "Project is archived");
    let missing = client
        .create_task_in_project(name("Other"), Some(ProjectId::generate()), at(60))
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
/// `reply(body)` and records the write bodies.
struct Stub {
    server: StubServer,
    bodies: Arc<Mutex<Vec<Value>>>,
}

impl Stub {
    fn start(
        task: &Value,
        project: &Value,
        reply: impl Fn(&Value) -> Value + Send + Sync + 'static,
    ) -> Self {
        let list = json!({"tasks": [task], "active_worklog": null, "projects": [project]});
        let bodies = Arc::new(Mutex::new(Vec::new()));
        let received = bodies.clone();
        let reply = Arc::new(reply);
        let write = move |Json(body): Json<Value>| {
            let received = received.clone();
            let reply = reply.clone();
            async move {
                received.lock().unwrap().push(body.clone());
                Json(json!({
                    "request_id": body["request_id"], "replayed": false, "result": reply(&body),
                }))
            }
        };
        let router = healthy_router()
            .route(
                "/v1/tasks",
                get(move || async move { Json(list) }).post(write.clone()),
            )
            .route("/v1/tasks/{id}", patch(write.clone()))
            .route("/v1/projects", post(write.clone()))
            .route("/v1/projects/{id}", patch(write));
        Self {
            server: StubServer::from_router(router),
            bodies,
        }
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
            let stub = Stub::start(&task, &project, move |body| {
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
                json!({"kind": kind, "value": value})
            });
            let mut client = connected(&stub.server.endpoint()).await.unwrap();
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
                    .create_task_in_project(name("Research"), Some(project_id), at(10))
                    .await
                    .map(|_| ()),
                _ => client
                    .move_task_to_project(task_id, None, Some(project_id), at(10))
                    .await
                    .map(|_| ()),
            };
            assert_eq!(stub.bodies.lock().unwrap().len(), 1, "{context}");
            assert_eq!(
                result.err().map(|error| error.failure().source()),
                altered.map(|_| ApplicationFailureSource::RemoteProtocol),
                "{context}"
            );
        }
    }
}
