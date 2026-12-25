use axum::http::{Method, StatusCode};
use jiff::Timestamp;
use serde_json::json;
use tempfile::TempDir;
use tracker_domain::{Task, TaskId, TaskName};
use tracker_storage::SqliteRepository;
use uuid::Uuid;

use crate::support::{assert_keys, at, call, create_fixture_task, state, whole_seconds_text, wire};

#[tokio::test]
async fn a_new_server_database_stays_empty_after_restart() {
    let temp = TempDir::new().unwrap();
    let path = temp.path().join("tracker.db");
    for _ in 0..2 {
        let router = tracker_server::router_for_database(&path).unwrap();
        let resources = state(&router).await;
        assert!(resources.0.tasks.is_empty());
        assert!(resources.1.active_worklog.is_none());
    }
    let repository = SqliteRepository::open(&path).unwrap();
    assert!(repository.list_tasks().unwrap().is_empty());
    assert!(repository.active_worklog().unwrap().is_none());
}

#[tokio::test]
async fn resource_reads_return_only_requested_data_and_include_task_activity() {
    let directory = TempDir::new().unwrap();
    let database = directory.path().join("resources.db");
    let outside = SqliteRepository::open(&database).unwrap();
    let active_task = Task::create(
        TaskId::generate(),
        TaskName::new("Current project").unwrap(),
        at(1),
    );
    let mut archived_task = Task::create(
        TaskId::generate(),
        TaskName::new("Finished project").unwrap(),
        at(2),
    );
    archived_task.archive(at(30));
    outside.create_task(active_task.clone()).unwrap();
    outside.create_task(archived_task.clone()).unwrap();
    let running = tracker_domain::Worklog::begin(
        tracker_domain::WorklogId::generate(),
        active_task.id(),
        at(100),
    );
    outside.insert_worklog(&running).unwrap();
    let router = tracker_server::router_for_database(&database).unwrap();

    let (status, tasks) = call(&router, Method::GET, "/v1/tasks", None).await;
    assert_eq!(status, StatusCode::OK);
    assert_keys(&tasks, &["tasks", "active_worklog", "projects"]);
    assert_eq!(tasks["tasks"].as_array().unwrap().len(), 2);
    assert_eq!(tasks["tasks"][0]["id"], archived_task.id().to_string());
    assert_eq!(tasks["tasks"][1]["latest_work_start"], wire(at(100)));
    assert_keys(
        &tasks["tasks"][0],
        &[
            "id",
            "name",
            "project_id",
            "archived",
            "created_at",
            "updated_at",
            "latest_work_start",
        ],
    );
    assert!(tasks["tasks"][0]["latest_work_start"].is_null());
    for (index, id) in [(0, archived_task.id()), (1, active_task.id())] {
        let (status, task) = call(&router, Method::GET, &format!("/v1/tasks/{id}"), None).await;
        assert_eq!(status, StatusCode::OK);
        assert_keys(&task, &["task"]);
        assert_eq!(task["task"], tasks["tasks"][index]);
    }
    let (status, tracking) = call(&router, Method::GET, "/v1/tracking", None).await;
    assert_eq!(status, StatusCode::OK);
    assert_keys(&tracking, &["active_worklog"]);
    assert_eq!(tracking["active_worklog"]["id"], running.id().to_string());
    assert_keys(
        &tracking["active_worklog"],
        &["id", "task_id", "start", "end"],
    );
    let (status, history) = call(
        &router,
        Method::GET,
        &format!("/v1/worklogs?task_id={}", active_task.id()),
        None,
    )
    .await;
    assert_eq!(status, StatusCode::OK);
    assert_keys(&history, &["worklogs", "next_cursor"]);
    assert_eq!(history["worklogs"][0], tracking["active_worklog"]);
}

#[tokio::test]
async fn resource_reads_distinguish_missing_ids_empty_history_and_invalid_parameters() {
    let directory = TempDir::new().unwrap();
    let router = tracker_server::router_for_database(&directory.path().join("missing.db")).unwrap();
    let task_id = create_fixture_task(&router, "Empty project").await;
    let (status, body) = call(
        &router,
        Method::GET,
        &format!("/v1/worklogs?task_id={task_id}"),
        None,
    )
    .await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(body["worklogs"], json!([]));
    for route in [
        format!("/v1/tasks/{}", Uuid::now_v7()),
        format!("/v1/worklogs?task_id={}", Uuid::now_v7()),
    ] {
        let (status, body) = call(&router, Method::GET, &route, None).await;
        assert_eq!(status, StatusCode::NOT_FOUND, "{route}: {body}");
        assert_eq!(body["code"], "not_found");
    }
    let removed = "/v1/state/task-list";
    let (status, body) = call(&router, Method::GET, removed, None).await;
    assert_eq!(status, StatusCode::NOT_FOUND, "{removed}: {body}");
    let as_of = whole_seconds_text(Timestamp::now());
    let preview_without_days = format!("/v1/tasks/inactive-preview?as_of={as_of}");
    for route in [
        "/v1/tasks?archived=false",
        "/v1/tasks?unexpected=true",
        "/v1/tasks/not-an-id",
        "/v1/worklogs?task_id=not-an-id",
        "/v1/worklogs?after_task_id=not-an-id",
        "/v1/worklogs?after_id=not-an-id",
        "/v1/worklogs?unexpected=true",
        "/v1/reports/task-totals",
        "/v1/tasks/inactive-preview?as_of=not-a-time",
        "/v1/tasks/inactive-preview?unexpected=true",
        &preview_without_days,
    ] {
        let (status, body) = call(&router, Method::GET, route, None).await;
        assert_eq!(status, StatusCode::BAD_REQUEST, "{route}: {body}");
        assert_keys(&body, &["code", "message"]);
        assert_eq!(body["code"], "invalid_request");
    }
}

#[tokio::test]
async fn aggregate_routes_load_empty_idle_state_and_validate_interval_parameters() {
    let directory = TempDir::new().unwrap();
    let router = tracker_server::router_for_database(&directory.path().join("empty.db")).unwrap();
    let (status, body) = call(&router, Method::GET, "/v1/tasks", None).await;
    assert_eq!(status, StatusCode::OK);
    let state: tracker_protocol::TaskListStateDto = serde_json::from_value(body.clone()).unwrap();
    assert!(state.tasks.is_empty());
    assert!(state.active_worklog.is_none());
    assert_keys(&body, &["tasks", "active_worklog", "projects"]);
    for query in [
        "",
        "?start=bad&end=bad&now=bad",
        "?start=1970-01-01T00:00:10Z&end=1970-01-01T00:00:10Z&now=1970-01-01T00:00:10Z",
        "?start=1970-01-01T00:00:00Z&end=1970-01-01T00:00:10Z",
        "?start=1970-01-01T00:00:00Z&end=1970-01-01T00:00:10Z&now=1970-01-01T00:00:05Z&extra=true",
    ] {
        let (status, _) = call(
            &router,
            Method::GET,
            &format!("/v1/state/daily-overview{query}"),
            None,
        )
        .await;
        assert_eq!(status, StatusCode::BAD_REQUEST, "{query}");
    }
    let uri = "/v1/state/daily-overview?start=1970-01-01T00:00:00Z&end=1970-01-01T00:00:10Z&now=1970-01-01T00:00:05Z";
    let (status, body) = call(&router, Method::GET, uri, None).await;
    assert_eq!(status, StatusCode::OK);
    let overview: tracker_protocol::DailyOverviewDto = serde_json::from_value(body).unwrap();
    assert!(overview.tasks.is_empty());
    assert!(overview.active_worklog.is_none());
    assert!(overview.totals.rows.is_empty());
    assert_eq!(overview.totals.total_us, 0);
}

#[tokio::test]
async fn aggregate_routes_refresh_both_resources_after_database_changes() {
    use tracker_domain::{Worklog, WorklogId};
    let directory = TempDir::new().unwrap();
    let database = directory.path().join("refresh.db");
    let outside = SqliteRepository::open(&database).unwrap();
    let router = tracker_server::router_for_database(&database).unwrap();
    let task = Task::create(
        TaskId::generate(),
        TaskName::new("New task").unwrap(),
        at(1),
    );
    outside.create_task(task.clone()).unwrap();
    let worklog = Worklog::begin(WorklogId::generate(), task.id(), at(2));
    outside.insert_worklog(&worklog).unwrap();
    for uri in [
        "/v1/tasks",
        "/v1/state/daily-overview?start=1970-01-01T00:00:00Z&end=1970-01-01T00:00:10Z&now=1970-01-01T00:00:05Z",
    ] {
        let (status, body) = call(&router, Method::GET, uri, None).await;
        assert_eq!(status, StatusCode::OK, "{body}");
        assert_eq!(body["tasks"][0]["id"], task.id().to_string());
        assert_eq!(body["tasks"][0]["latest_work_start"], wire(at(2)));
        assert_eq!(body["active_worklog"]["id"], worklog.id().to_string());
        assert_eq!(body["active_worklog"]["task_id"], body["tasks"][0]["id"]);
        if uri.contains("daily-overview") {
            assert_eq!(body["total_us"], 3_000_000);
        }
    }
}
