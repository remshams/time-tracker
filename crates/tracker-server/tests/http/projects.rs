use axum::http::{Method, StatusCode};
use serde_json::{Value, json};
use tempfile::TempDir;
use tracker_storage::SqliteRepository;
use uuid::Uuid;

use crate::support::{at, call, create_fixture_task, guard, merge, wire};

/// A database with an archived project, opened by a new router.
fn router_with_archived_project(directory: &TempDir) -> (axum::Router, String) {
    let database = directory.path().join("projects.db");
    let archived = tracker_domain::Project::rehydrate(
        tracker_domain::ProjectId::generate(),
        tracker_domain::ProjectName::new("Initech").unwrap(),
        true,
        at(1),
        at(2),
    )
    .unwrap();
    SqliteRepository::open(&database)
        .unwrap()
        .create_project(&archived)
        .unwrap();
    let router = tracker_server::router_for_database(&database).unwrap();
    (router, archived.id().to_string())
}

async fn create_project(router: &axum::Router, name: &str) -> (StatusCode, Value) {
    let request = merge(
        json!({"project_id": Uuid::now_v7().to_string(), "name": name, "occurred_at": wire(at(10))}),
        guard(),
    );
    call(router, Method::POST, "/v1/projects", Some(request)).await
}

async fn move_task(
    router: &axum::Router,
    task: &str,
    expected: Option<&str>,
    project: Option<&str>,
) -> (StatusCode, Value) {
    let request = merge(
        json!({
            "action": "move_to_project", "expected_project_id": expected,
            "project_id": project, "occurred_at": wire(at(30)),
        }),
        guard(),
    );
    call(
        router,
        Method::PATCH,
        &format!("/v1/tasks/{task}"),
        Some(request),
    )
    .await
}

#[tokio::test]
async fn every_task_list_read_returns_all_projects_with_the_tasks_that_point_to_them() {
    let directory = TempDir::new().unwrap();
    let (router, archived) = router_with_archived_project(&directory);
    let (status, created) = create_project(&router, "Globex").await;
    assert_eq!(status, StatusCode::OK, "{created}");
    let globex = created["result"]["value"].clone();
    assert_eq!(created["result"]["kind"], "project");
    assert_eq!(globex["name"], "Globex");
    let (_, empty) = create_project(&router, "Empty").await;
    let task = Uuid::now_v7().to_string();
    let request = merge(
        json!({"task_id": task, "name": "Review", "project_id": globex["id"], "occurred_at": wire(at(20))}),
        guard(),
    );
    let (status, body) = call(&router, Method::POST, "/v1/tasks", Some(request)).await;
    assert_eq!(status, StatusCode::OK, "{body}");
    assert_eq!(body["result"]["value"]["project_id"], globex["id"]);
    create_fixture_task(&router, "Inbox").await;
    let set = json!({"task_id": task, "worklog_id": Uuid::now_v7().to_string(), "expected_active": null, "occurred_at": wire(at(40))});
    let (status, body) = call(
        &router,
        Method::PUT,
        "/v1/tracking",
        Some(merge(set, guard())),
    )
    .await;
    assert_eq!(status, StatusCode::OK, "{body}");

    let mut expected = vec![archived.clone(), globex["id"].as_str().unwrap().to_owned()];
    expected.push(empty["result"]["value"]["id"].as_str().unwrap().to_owned());
    expected.sort();
    let interval = "start=1970-01-01T00:00:00Z&end=1970-01-02T00:00:00Z&now=1970-01-01T00:01:00Z";
    for route in [
        "/v1/tasks".to_owned(),
        format!("/v1/state/daily-overview?{interval}"),
        "/v1/state/worklog-range?from=1970-01-01T00:00:00Z&to=1970-01-02T00:00:00Z".to_owned(),
    ] {
        let (status, body) = call(&router, Method::GET, &route, None).await;
        assert_eq!(status, StatusCode::OK, "{route}: {body}");
        let ids: Vec<&str> = body["projects"]
            .as_array()
            .unwrap()
            .iter()
            .map(|project| project["id"].as_str().unwrap())
            .collect();
        assert_eq!(ids, expected, "{route}");
        assert_eq!(body["projects"][0]["archived"], true, "{route}");
        let review = body["tasks"]
            .as_array()
            .unwrap()
            .iter()
            .find(|item| item["id"] == task.as_str())
            .unwrap();
        assert_eq!(review["project_id"], globex["id"], "{route}");
    }
    let (_, tasks) = call(&router, Method::GET, "/v1/tasks", None).await;
    let inbox = tasks["tasks"]
        .as_array()
        .unwrap()
        .iter()
        .find(|item| item["name"] == "Inbox")
        .unwrap();
    assert_eq!(inbox["project_id"], Value::Null);
}

#[tokio::test]
async fn project_writes_replay_their_receipt_and_refuse_taken_names_and_stale_renames() {
    let directory = TempDir::new().unwrap();
    let (router, archived) = router_with_archived_project(&directory);
    let id = Uuid::now_v7().to_string();
    let create = merge(
        json!({"project_id": id, "name": "Globex", "occurred_at": wire(at(10))}),
        guard(),
    );
    let (status, first) = call(&router, Method::POST, "/v1/projects", Some(create.clone())).await;
    assert_eq!(status, StatusCode::OK, "{first}");
    let (status, replay) = call(&router, Method::POST, "/v1/projects", Some(create.clone())).await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(replay["replayed"], true);
    assert_eq!(replay["result"], first["result"]);
    let mut reused = create.clone();
    reused["name"] = json!("Acme");
    let (status, body) = call(&router, Method::POST, "/v1/projects", Some(reused)).await;
    assert_eq!(
        (status, body["code"].clone()),
        (StatusCode::CONFLICT, json!("conflict"))
    );

    for name in ["GLOBEX", "initech"] {
        let (status, body) = create_project(&router, name).await;
        assert_eq!(status, StatusCode::BAD_REQUEST, "{name}");
        assert_eq!(body["code"], "invalid_request");
        assert_eq!(body["message"], "Another project already has this name");
    }
    let (status, body) = create_project(&router, " ").await;
    assert_eq!(
        (status, body["code"].clone()),
        (StatusCode::BAD_REQUEST, json!("invalid_request"))
    );

    let rename = |expected: &str, name: &str| {
        merge(
            json!({"action": "rename", "expected_name": expected, "name": name, "occurred_at": wire(at(20))}),
            guard(),
        )
    };
    let route = format!("/v1/projects/{id}");
    let (status, body) = call(
        &router,
        Method::PATCH,
        &route,
        Some(rename("Globex", "Globex Corp")),
    )
    .await;
    assert_eq!(status, StatusCode::OK, "{body}");
    assert_eq!(body["result"]["value"]["name"], "Globex Corp");
    assert_eq!(body["result"]["value"]["updated_at"], wire(at(20)));
    let (status, body) = call(
        &router,
        Method::PATCH,
        &route,
        Some(rename("Globex", "Acme")),
    )
    .await;
    assert_eq!(status, StatusCode::CONFLICT, "{body}");
    assert_eq!(body["code"], "conflict");
    assert_eq!(body["message"], "Project changed in another client");
    let (status, body) = call(
        &router,
        Method::PATCH,
        &route,
        Some(rename("Globex Corp", "Initech")),
    )
    .await;
    assert_eq!(
        (status, body["message"].clone()),
        (
            StatusCode::BAD_REQUEST,
            json!("Another project already has this name")
        )
    );
    let missing = format!("/v1/projects/{}", Uuid::now_v7());
    let (status, body) = call(
        &router,
        Method::PATCH,
        &missing,
        Some(rename("Globex", "Acme")),
    )
    .await;
    assert_eq!(
        (status, body["message"].clone()),
        (StatusCode::BAD_REQUEST, json!("Project not found"))
    );
    let (status, body) = call(
        &router,
        Method::PATCH,
        "/v1/projects/not-an-id",
        Some(rename("Globex", "Acme")),
    )
    .await;
    assert_eq!(
        (status, body["message"].clone()),
        (StatusCode::BAD_REQUEST, json!("invalid project id"))
    );
    let (_, tasks) = call(&router, Method::GET, "/v1/tasks", None).await;
    let names: Vec<&Value> = tasks["projects"]
        .as_array()
        .unwrap()
        .iter()
        .map(|project| &project["name"])
        .collect();
    let expected = if archived < id {
        ["Initech", "Globex Corp"]
    } else {
        ["Globex Corp", "Initech"]
    };
    assert_eq!(names, expected);
}

#[tokio::test]
async fn a_task_moves_between_projects_only_from_the_reviewed_one_and_never_into_an_archived_one() {
    let directory = TempDir::new().unwrap();
    let (router, archived) = router_with_archived_project(&directory);
    let (_, globex) = create_project(&router, "Globex").await;
    let globex = globex["result"]["value"]["id"].as_str().unwrap().to_owned();
    let task = create_fixture_task(&router, "Review").await;

    let (status, body) = move_task(&router, &task, None, Some(&globex)).await;
    assert_eq!(status, StatusCode::OK, "{body}");
    assert_eq!(body["result"]["value"]["project_id"], json!(globex));
    assert_eq!(body["result"]["value"]["updated_at"], wire(at(30)));
    let (status, body) = move_task(&router, &task, None, None).await;
    assert_eq!(
        (status, body["code"].clone()),
        (StatusCode::CONFLICT, json!("conflict"))
    );
    for (target, message) in [
        (archived.clone(), "Project is archived"),
        (Uuid::now_v7().to_string(), "Project not found"),
        ("not-an-id".to_owned(), "invalid project id"),
    ] {
        let (status, body) = move_task(&router, &task, Some(&globex), Some(&target)).await;
        assert_eq!(
            (status, body["message"].clone()),
            (StatusCode::BAD_REQUEST, json!(message))
        );
        let request = merge(
            json!({"task_id": Uuid::now_v7().to_string(), "name": "Other", "project_id": target, "occurred_at": wire(at(20))}),
            guard(),
        );
        let (status, body) = call(&router, Method::POST, "/v1/tasks", Some(request)).await;
        assert_eq!(
            (status, body["message"].clone()),
            (StatusCode::BAD_REQUEST, json!(message))
        );
    }
    let (status, body) = move_task(&router, &task, Some(&globex), None).await;
    assert_eq!(status, StatusCode::OK, "{body}");
    assert_eq!(body["result"]["value"]["project_id"], Value::Null);
    let (_, tasks) = call(&router, Method::GET, "/v1/tasks", None).await;
    assert_eq!(tasks["tasks"].as_array().unwrap().len(), 1);
}
