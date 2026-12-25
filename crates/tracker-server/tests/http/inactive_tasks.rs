use axum::http::{Method, StatusCode};
use jiff::{SignedDuration, Timestamp};
use serde_json::{Value, json};
use tempfile::TempDir;
use tracker_domain::{Task, TaskId, TaskName};
use tracker_protocol::{InactiveTaskPreviewDto, MutationDto, MutationResultDto};
use tracker_storage::SqliteRepository;
use uuid::Uuid;

use crate::support::{
    assert_keys, call, create_fixture_task, guard, merge, preview_uri, state, whole_seconds_text,
    wire,
};

fn archive_request(preview: &InactiveTaskPreviewDto) -> Value {
    merge(
        json!({
            "as_of": wire(preview.as_of),
            "inactive_days": preview.inactive_days,
        }),
        guard(),
    )
}

#[tokio::test]
async fn inactive_preview_archives_once_and_replays_the_same_result() {
    let directory = TempDir::new().unwrap();
    let router = tracker_server::router_for_database(&directory.path().join("tracker.db")).unwrap();
    let as_of = Timestamp::now();
    let created_at = as_of - SignedDuration::from_hours(24 * 20);
    let create = merge(
        json!({
            "task_id": Uuid::now_v7().to_string(),
            "name": "Old planning task",
            "occurred_at": wire(created_at),
        }),
        guard(),
    );
    let (status, body) = call(&router, Method::POST, "/v1/tasks", Some(create)).await;
    assert_eq!(status, StatusCode::OK, "{body}");

    let (status, body) = call(&router, Method::GET, &preview_uri(as_of), None).await;
    assert_eq!(status, StatusCode::OK, "{body}");
    assert_keys(
        &body,
        &["as_of", "inactive_days", "count", "candidate_task_ids"],
    );
    let preview: InactiveTaskPreviewDto = serde_json::from_value(body).unwrap();
    assert_eq!(preview.count, 1);
    assert_eq!(preview.inactive_days, 14);
    assert_eq!(preview.candidate_task_ids.len(), 1);

    let request = archive_request(&preview);
    assert_eq!(request.as_object().unwrap().len(), 3);
    assert!(Uuid::parse_str(request["request_id"].as_str().unwrap()).is_ok());
    let (status, first) = call(
        &router,
        Method::POST,
        "/v1/tasks/archive-inactive",
        Some(request.clone()),
    )
    .await;
    assert_eq!(status, StatusCode::OK, "{first}");
    let mutation: MutationDto = serde_json::from_value(first.clone()).unwrap();
    assert_eq!(
        mutation.result,
        MutationResultDto::ArchivedInactive { count: 1 }
    );
    assert!(
        state(&router)
            .await
            .0
            .tasks
            .iter()
            .any(|item| { item.name == "Old planning task" && item.archived })
    );
    let (status, replay) = call(
        &router,
        Method::POST,
        "/v1/tasks/archive-inactive",
        Some(request.clone()),
    )
    .await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(replay["result"], first["result"]);
    assert_eq!(replay["replayed"], true);

    let mut changed_request = request.clone();
    changed_request["as_of"] = wire(as_of + SignedDuration::from_secs(1));
    let (status, body) = call(
        &router,
        Method::POST,
        "/v1/tasks/archive-inactive",
        Some(changed_request),
    )
    .await;
    assert_eq!(status, StatusCode::CONFLICT, "{body}");
    assert_eq!(body["code"], "conflict");
    assert!(state(&router).await.0.tasks[0].archived);

    let archived_id = &state(&router).await.0.tasks[0].id;
    let restore = merge(
        json!({"action": "restore", "occurred_at": wire(as_of)}),
        guard(),
    );
    let (status, body) = call(
        &router,
        Method::PATCH,
        &format!("/v1/tasks/{archived_id}"),
        Some(restore),
    )
    .await;
    assert_eq!(status, StatusCode::OK, "{body}");
    let restored: MutationDto = serde_json::from_value(body).unwrap();
    assert!(matches!(restored.result, MutationResultDto::Task(ref task) if !task.archived));
    assert!(!state(&router).await.0.tasks[0].archived);

    let (status, body) = call(
        &router,
        Method::POST,
        "/v1/tasks/archive-inactive",
        Some(request),
    )
    .await;
    assert_eq!(status, StatusCode::OK, "{body}");
    let replay: MutationDto = serde_json::from_value(body).unwrap();
    assert_eq!(replay.result, mutation.result);
    assert!(replay.replayed);
    assert!(!state(&router).await.0.tasks[0].archived);
}

fn candidates_uri(as_of: Timestamp, days: u32) -> String {
    format!(
        "/v1/tasks/inactive-preview?as_of={}&inactive_days={days}",
        whole_seconds_text(as_of)
    )
}

#[tokio::test]
async fn configurable_candidates_include_every_task_and_archive_the_chosen_period() {
    let directory = TempDir::new().unwrap();
    let database = directory.path().join("tracker.db");
    let router = tracker_server::router_for_database(&database).unwrap();
    let outside = SqliteRepository::open(&database).unwrap();
    let as_of = Timestamp::new(Timestamp::now().as_second(), 0).unwrap();
    for index in 0..8 {
        outside
            .create_task(Task::create(
                TaskId::generate(),
                TaskName::new(&format!("Planning task {index}")).unwrap(),
                as_of - SignedDuration::from_hours(24 * 10 + index),
            ))
            .unwrap();
    }
    let running_id = TaskId::generate();
    outside
        .create_task(Task::create(
            running_id,
            TaskName::new("Running planning").unwrap(),
            as_of - SignedDuration::from_hours(24 * 40),
        ))
        .unwrap();
    let worklog = tracker_domain::Worklog::begin(
        tracker_domain::WorklogId::generate(),
        running_id,
        as_of - SignedDuration::from_hours(24 * 35),
    );
    outside.insert_worklog(&worklog).unwrap();
    let (status, body) = call(&router, Method::GET, &candidates_uri(as_of, 7), None).await;
    assert_eq!(status, StatusCode::OK, "{body}");
    assert_keys(
        &body,
        &["as_of", "inactive_days", "count", "candidate_task_ids"],
    );
    assert_eq!(body["inactive_days"], 7);
    let preview: InactiveTaskPreviewDto = serde_json::from_value(body).unwrap();
    assert_eq!(preview.as_of, as_of);
    assert_eq!(preview.count, 8);
    assert_eq!(preview.candidate_task_ids.len(), 8);
    for id in &preview.candidate_task_ids {
        let task = outside.find_task(id.parse().unwrap()).unwrap().unwrap();
        assert!(!task.is_archived());
        assert!(task.created_at() < as_of - SignedDuration::from_hours(24 * 7));
    }
    let (status, body) = call(&router, Method::GET, &candidates_uri(as_of, 30), None).await;
    assert_eq!(status, StatusCode::OK, "{body}");
    assert!(body["candidate_task_ids"].as_array().unwrap().is_empty());
    let request = merge(
        json!({"as_of": wire(preview.as_of), "inactive_days": preview.inactive_days}),
        guard(),
    );
    let (status, body) = call(
        &router,
        Method::POST,
        "/v1/tasks/archive-inactive",
        Some(request),
    )
    .await;
    assert_eq!(status, StatusCode::OK, "{body}");
    let mutation: MutationDto = serde_json::from_value(body).unwrap();
    assert_eq!(
        mutation.result,
        MutationResultDto::ArchivedInactive { count: 8 }
    );
    assert_eq!(
        state(&router).await.1.active_worklog.as_ref().unwrap().id,
        worklog.id().to_string()
    );
    assert_eq!(outside.active_worklog().unwrap(), Some(worklog));
    assert!(
        !outside
            .find_task(running_id)
            .unwrap()
            .unwrap()
            .is_archived()
    );
}

#[tokio::test]
async fn configurable_archive_recomputes_candidates_and_preserves_original_receipts() {
    let directory = TempDir::new().unwrap();
    let database = directory.path().join("tracker.db");
    let router = tracker_server::router_for_database(&database).unwrap();
    let outside = SqliteRepository::open(&database).unwrap();
    let as_of = Timestamp::now();
    let old = Task::create(
        TaskId::generate(),
        TaskName::new("Old planning").unwrap(),
        as_of - SignedDuration::from_hours(24 * 20),
    );
    outside.create_task(old.clone()).unwrap();
    let (status, body) = call(&router, Method::GET, &candidates_uri(as_of, 7), None).await;
    assert_eq!(status, StatusCode::OK, "{body}");
    let preview: InactiveTaskPreviewDto = serde_json::from_value(body).unwrap();
    assert_eq!(preview.candidate_task_ids.len(), 1);
    outside
        .rename_task(old.id(), TaskName::new("Updated planning").unwrap(), as_of)
        .unwrap();
    let added = Task::create(
        TaskId::generate(),
        TaskName::new("Added planning").unwrap(),
        as_of - SignedDuration::from_hours(24 * 10),
    );
    outside.create_task(added.clone()).unwrap();
    let request = merge(
        json!({"as_of": wire(preview.as_of), "inactive_days": preview.inactive_days}),
        guard(),
    );
    let (status, body) = call(
        &router,
        Method::POST,
        "/v1/tasks/archive-inactive",
        Some(request.clone()),
    )
    .await;
    assert_eq!(status, StatusCode::OK, "{body}");
    let first: MutationDto = serde_json::from_value(body).unwrap();
    assert_eq!(
        first.result,
        MutationResultDto::ArchivedInactive { count: 1 }
    );
    assert!(!outside.find_task(old.id()).unwrap().unwrap().is_archived());
    assert!(
        outside
            .find_task(added.id())
            .unwrap()
            .unwrap()
            .is_archived()
    );
    let restore = merge(
        json!({"action":"restore", "occurred_at": wire(as_of)}),
        guard(),
    );
    let (status, body) = call(
        &router,
        Method::PATCH,
        &format!("/v1/tasks/{}", added.id()),
        Some(restore),
    )
    .await;
    assert_eq!(status, StatusCode::OK, "{body}");
    let (status, body) = call(
        &router,
        Method::POST,
        "/v1/tasks/archive-inactive",
        Some(request.clone()),
    )
    .await;
    assert_eq!(status, StatusCode::OK, "{body}");
    let replay: MutationDto = serde_json::from_value(body).unwrap();
    assert_eq!(replay.result, first.result);
    assert!(replay.replayed);
    let restored = state(&router).await;
    assert!(
        restored
            .0
            .tasks
            .iter()
            .any(|item| item.id == added.id().to_string() && !item.archived)
    );
    let mut changed_request = request;
    changed_request["inactive_days"] = json!(30);
    let (status, body) = call(
        &router,
        Method::POST,
        "/v1/tasks/archive-inactive",
        Some(changed_request),
    )
    .await;
    assert_eq!(status, StatusCode::CONFLICT, "{body}");
    assert_eq!(body["code"], "conflict");
    assert_eq!(state(&router).await, restored);
}

#[tokio::test]
async fn configurable_archive_validates_days_and_time_without_writing() {
    let directory = TempDir::new().unwrap();
    let router = tracker_server::router_for_database(&directory.path().join("tracker.db")).unwrap();
    create_fixture_task(&router, "Planning").await;
    let before = state(&router).await;
    let as_of = Timestamp::now();
    for days in [0, u32::MAX] {
        let (status, _) = call(&router, Method::GET, &candidates_uri(as_of, days), None).await;
        assert_eq!(status, StatusCode::BAD_REQUEST);
        let request = merge(
            json!({"as_of": wire(as_of), "inactive_days": days}),
            guard(),
        );
        let (status, body) = call(
            &router,
            Method::POST,
            "/v1/tasks/archive-inactive",
            Some(request),
        )
        .await;
        assert_eq!(status, StatusCode::BAD_REQUEST, "{body}");
        assert_eq!(body["code"], "invalid_request");
        assert_eq!(state(&router).await, before);
    }
    for invalid_time in [
        as_of - SignedDuration::from_mins(16),
        as_of + SignedDuration::from_mins(16),
    ] {
        let (status, _) = call(&router, Method::GET, &candidates_uri(invalid_time, 7), None).await;
        assert_eq!(status, StatusCode::BAD_REQUEST);
        let request = merge(
            json!({"as_of": wire(invalid_time), "inactive_days": 7}),
            guard(),
        );
        let (status, _) = call(
            &router,
            Method::POST,
            "/v1/tasks/archive-inactive",
            Some(request),
        )
        .await;
        assert_eq!(status, StatusCode::BAD_REQUEST);
        assert_eq!(state(&router).await, before);
    }
    for fields in [
        json!({"as_of":wire(as_of)}),
        json!({"as_of":wire(as_of),"inactive_days":7,"unexpected":true}),
        json!({"as_of":wire(as_of),"inactive_days":-1}),
    ] {
        let (status, _) = call(
            &router,
            Method::POST,
            "/v1/tasks/archive-inactive",
            Some(merge(fields, guard())),
        )
        .await;
        assert_eq!(status, StatusCode::BAD_REQUEST);
        assert_eq!(state(&router).await, before);
    }
}
