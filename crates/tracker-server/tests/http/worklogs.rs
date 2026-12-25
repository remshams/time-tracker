use axum::http::{Method, StatusCode};
use jiff::SignedDuration;
use serde_json::{Value, json};
use tempfile::TempDir;
use tracker_domain::{Task, TaskId, TaskName};
use tracker_protocol::{MutationDto, MutationResultDto};
use tracker_storage::SqliteRepository;
use uuid::Uuid;

use crate::support::{
    assert_keys, at, call, completed_worklog, create_fixture_task, guard, history_worklog, merge,
    state, wire, write,
};

#[tokio::test]
async fn worklog_page_routes_validate_complete_nonnegative_cursors() {
    let temp = TempDir::new().unwrap();
    let router = tracker_server::router_for_database(&temp.path().join("tracker.db")).unwrap();
    let task_id = create_fixture_task(&router, "Worklog project").await;
    let worklog_id = Uuid::now_v7().to_string();
    for suffix in [
        format!("after_id={worklog_id}"),
        "after_revision=0".to_owned(),
        format!("after_id={worklog_id}&after_revision=-1"),
        "after_id=invalid&after_revision=0".to_owned(),
        "after_start=2026-01-01T00:00:00Z".to_owned(),
        format!("after_task_id={task_id}"),
    ] {
        for prefix in [format!("task_id={task_id}&"), String::new()] {
            let route = format!("/v1/worklogs?{prefix}{suffix}");
            let (status, body) = call(&router, Method::GET, &route, None).await;
            assert_eq!(status, StatusCode::BAD_REQUEST, "{route}: {body}");
            assert_eq!(body["code"], "invalid_request");
        }
    }
    for route in [
        format!("/v1/worklogs?task_id={task_id}&after_id={worklog_id}&after_revision=0"),
        format!("/v1/worklogs?after_id={worklog_id}&after_revision=0"),
    ] {
        let (status, body) = call(&router, Method::GET, &route, None).await;
        assert_eq!(status, StatusCode::CONFLICT, "{route}: {body}");
    }
}

#[tokio::test]
async fn history_continuations_keep_collection_scope_and_reject_invalidated_cursors() {
    let directory = TempDir::new().unwrap();
    let database = directory.path().join("pages.db");
    let outside = SqliteRepository::open(&database).unwrap();
    let first = Task::create(
        TaskId::generate(),
        TaskName::new("First project").unwrap(),
        at(0),
    );
    let second = Task::create(
        TaskId::generate(),
        TaskName::new("Second project").unwrap(),
        at(0),
    );
    outside.create_task(first.clone()).unwrap();
    outside.create_task(second.clone()).unwrap();
    for index in 0..52 {
        let start = at(100 + index * 10);
        let worklog = tracker_domain::Worklog::new(
            tracker_domain::WorklogId::generate(),
            first.id(),
            start,
            Some(start + SignedDuration::from_secs(5)),
        )
        .unwrap();
        outside.insert_worklog(&worklog).unwrap();
    }
    let router = tracker_server::router_for_database(&database).unwrap();
    let (_, filtered) = call(
        &router,
        Method::GET,
        &format!("/v1/worklogs?task_id={}", first.id()),
        None,
    )
    .await;
    let (_, global) = call(&router, Method::GET, "/v1/worklogs", None).await;
    assert_keys(&global, &["worklogs", "next_cursor"]);
    assert_eq!(filtered["worklogs"].as_array().unwrap().len(), 50);
    assert_eq!(global["worklogs"].as_array().unwrap().len(), 50);
    let cursor = &filtered["next_cursor"];
    assert_keys(cursor, &["id", "revision"]);
    assert_keys(&global["next_cursor"], &["id", "revision"]);
    let continuation = format!(
        "after_id={}&after_revision={}",
        cursor["id"].as_str().unwrap(),
        cursor["revision"]
    );
    let valid_filtered = format!("/v1/worklogs?task_id={}&{continuation}", first.id());
    let (_, next) = call(&router, Method::GET, &valid_filtered, None).await;
    assert_eq!(next["worklogs"].as_array().unwrap().len(), 2);
    assert!(next["next_cursor"].is_null());
    assert!(
        next["worklogs"][0]["start"].as_str().unwrap()
            < filtered["worklogs"][49]["start"].as_str().unwrap()
    );
    let global_cursor = &global["next_cursor"];
    let global_continuation = format!(
        "after_id={}&after_revision={}",
        global_cursor["id"].as_str().unwrap(),
        global_cursor["revision"]
    );
    let (_, next_global) = call(
        &router,
        Method::GET,
        &format!("/v1/worklogs?{global_continuation}"),
        None,
    )
    .await;
    assert_eq!(next_global["worklogs"].as_array().unwrap().len(), 2);
    for route in [
        format!(
            "/v1/worklogs?task_id={}&after_task_id={}&{continuation}",
            first.id(),
            second.id()
        ),
        format!("/v1/worklogs?after_task_id={}&{continuation}", first.id()),
        format!(
            "/v1/worklogs?task_id={}&after_task_id={}",
            first.id(),
            first.id()
        ),
    ] {
        let (status, body) = call(&router, Method::GET, &route, None).await;
        assert_eq!(status, StatusCode::BAD_REQUEST, "{route}: {body}");
        assert_eq!(body["code"], "invalid_request");
    }
    let edit = merge(
        json!({"action":"correct","expected_start":filtered["worklogs"][0]["start"],"expected_end":filtered["worklogs"][0]["end"],"replacement_start":wire(at(609)),"replacement_end":wire(at(615)),"occurred_at":wire(at(1000))}),
        guard(),
    );
    let (status, body) = call(
        &router,
        Method::PATCH,
        &format!(
            "/v1/worklogs/{}",
            filtered["worklogs"][0]["id"].as_str().unwrap()
        ),
        Some(edit),
    )
    .await;
    assert_eq!(status, StatusCode::OK, "{body}");
    for route in [
        valid_filtered,
        format!("/v1/worklogs?{global_continuation}"),
    ] {
        let (status, body) = call(&router, Method::GET, &route, None).await;
        assert_eq!(status, StatusCode::CONFLICT);
        assert_eq!(body["code"], "worklog_history_changed");
    }
}

#[tokio::test]
async fn zero_duration_commands_reject_equal_canonical_instants_without_writes() {
    let temp = TempDir::new().unwrap();
    let router = tracker_server::router_for_database(&temp.path().join("tracker.db")).unwrap();
    let first = create_fixture_task(&router, "First task").await;
    let second = create_fixture_task(&router, "Second task").await;
    let worklog_id = Uuid::now_v7().to_string();
    let start = merge(
        json!({"task_id":first,"worklog_id":worklog_id,"expected_active":null,"occurred_at":wire(at(100))}),
        guard(),
    );
    let (status, body) = call(&router, Method::PUT, "/v1/tracking", Some(start)).await;
    assert_eq!(status, StatusCode::OK, "{body}");
    let before = state(&router).await;
    let (_, history) = call(&router, Method::GET, "/v1/worklogs", None).await;
    for instant in [at(100), at(100) + SignedDuration::from_nanos(999)] {
        for task in [None, Some(second.clone())] {
            let new_id = task.as_ref().map(|_| Uuid::now_v7().to_string());
            let request = merge(
                json!({"task_id":task,"worklog_id":new_id,"expected_active":worklog_id,"occurred_at":wire(instant)}),
                guard(),
            );
            let (status, body) = call(&router, Method::PUT, "/v1/tracking", Some(request)).await;
            assert_eq!(status, StatusCode::BAD_REQUEST, "{body}");
            assert!(body["message"].as_str().unwrap().contains("later than"));
            assert_eq!(state(&router).await, before);
            assert_eq!(
                call(&router, Method::GET, "/v1/worklogs", None).await.1,
                history
            );
        }
    }
    let stop = merge(
        json!({"task_id":null,"worklog_id":null,"expected_active":worklog_id,"occurred_at":wire(at(101))}),
        guard(),
    );
    let (status, body) = call(&router, Method::PUT, "/v1/tracking", Some(stop)).await;
    assert_eq!(status, StatusCode::OK, "{body}");
    let before = state(&router).await;
    for end in [at(100), at(100) + SignedDuration::from_nanos(999)] {
        let correction = merge(
            json!({"action":"correct","expected_start":wire(at(100)),"expected_end":wire(at(101)),"replacement_start":wire(at(100)),"replacement_end":wire(end),"occurred_at":wire(at(102))}),
            guard(),
        );
        let (status, body) = call(
            &router,
            Method::PATCH,
            &format!("/v1/worklogs/{worklog_id}"),
            Some(correction),
        )
        .await;
        assert_eq!(status, StatusCode::BAD_REQUEST, "{body}");
        assert_eq!(state(&router).await, before);
        let stored = history_worklog(&router, &worklog_id).await.unwrap();
        assert_eq!(stored["end"], wire(at(101)));
    }
}

fn split_request(task_id: &str, start: i64, end: Option<i64>, split_at: i64) -> Value {
    json!({
        "expected_task_id": task_id,
        "expected_start": wire(at(start)),
        "expected_end": end.map(at).map(wire),
        "split_at": wire(at(split_at)),
        "later_worklog_id": Uuid::now_v7().to_string(),
        "occurred_at": wire(at(1_000)),
    })
}

#[tokio::test]
async fn split_returns_both_halves_and_replays_the_receipt() {
    let temp = TempDir::new().unwrap();
    let router = tracker_server::router_for_database(&temp.path().join("tracker.db")).unwrap();
    let task = create_fixture_task(&router, "Split task").await;
    let original = completed_worklog(&router, &task, 100, 200).await;
    let route = format!("/v1/worklogs/{original}/split");
    let request = merge(split_request(&task, 100, Some(200), 150), guard());
    let later_id = request["later_worklog_id"].as_str().unwrap().to_owned();

    let (status, body) = call(&router, Method::POST, &route, Some(request.clone())).await;
    assert_eq!(status, StatusCode::OK, "{body}");
    let receipt: MutationDto = serde_json::from_value(body).unwrap();
    assert!(!receipt.replayed);
    let MutationResultDto::WorklogSplit { earlier, later } = &receipt.result else {
        panic!("unexpected result {:?}", receipt.result);
    };
    assert_eq!(
        (earlier.id.as_str(), earlier.start, earlier.end),
        (original.as_str(), at(100), Some(at(150)))
    );
    assert_eq!(
        (
            later.id.as_str(),
            later.task_id.as_str(),
            later.start,
            later.end
        ),
        (later_id.as_str(), task.as_str(), at(150), Some(at(200)))
    );
    assert_eq!(
        history_worklog(&router, &original).await.unwrap()["end"],
        wire(at(150))
    );
    assert_eq!(
        history_worklog(&router, &later_id).await.unwrap()["start"],
        wire(at(150))
    );

    let (status, body) = call(&router, Method::POST, &route, Some(request)).await;
    assert_eq!(status, StatusCode::OK, "{body}");
    let replay: MutationDto = serde_json::from_value(body).unwrap();
    assert!(replay.replayed);
    assert_eq!(replay.result, receipt.result);
}

#[tokio::test]
async fn splitting_the_active_worklog_can_move_tracking_to_another_task() {
    let temp = TempDir::new().unwrap();
    let router = tracker_server::router_for_database(&temp.path().join("tracker.db")).unwrap();
    let task = create_fixture_task(&router, "Meeting").await;
    let destination = create_fixture_task(&router, "Review").await;
    let active = Uuid::now_v7().to_string();
    write(
        &router,
        Method::PUT,
        "/v1/tracking",
        json!({"task_id":task,"worklog_id":active,"expected_active":null,"occurred_at":wire(at(100))}),
    )
    .await;
    let mut request = split_request(&task, 100, None, 150);
    request["movement"] = json!({"half":"later","destination_task_id":destination});
    let later_id = request["later_worklog_id"].as_str().unwrap().to_owned();

    let receipt = write(
        &router,
        Method::POST,
        &format!("/v1/worklogs/{active}/split"),
        request,
    )
    .await;

    assert!(matches!(
        &receipt.result,
        MutationResultDto::WorklogSplit { earlier, later }
            if earlier.task_id == task && earlier.end == Some(at(150))
                && later.task_id == destination && later.end.is_none()
    ));
    let tracking = state(&router).await.1.active_worklog.unwrap();
    assert_eq!(
        (tracking.id, tracking.task_id, tracking.start),
        (later_id, destination, at(150))
    );
}

#[tokio::test]
async fn split_errors_keep_their_status_codes_and_change_nothing() {
    let temp = TempDir::new().unwrap();
    let router = tracker_server::router_for_database(&temp.path().join("tracker.db")).unwrap();
    let task = create_fixture_task(&router, "Split task").await;
    let other = create_fixture_task(&router, "Other task").await;
    let original = completed_worklog(&router, &task, 100, 200).await;
    completed_worklog(&router, &other, 170, 180).await;
    let route = format!("/v1/worklogs/{original}/split");
    let missing_route = format!("/v1/worklogs/{}/split", Uuid::now_v7());
    let with_movement = |half: &str, destination: &str| {
        let mut request = split_request(&task, 100, Some(200), 150);
        request["movement"] = json!({"half":half,"destination_task_id":destination});
        request
    };
    let mut invalid_later_id = split_request(&task, 100, Some(200), 150);
    invalid_later_id["later_worklog_id"] = json!("not-an-id");

    for (uri, request, status, code) in [
        (
            &route,
            split_request(&task, 100, Some(201), 150),
            StatusCode::CONFLICT,
            "worklog_changed",
        ),
        (
            &route,
            split_request(&other, 100, Some(200), 150),
            StatusCode::CONFLICT,
            "worklog_changed",
        ),
        (
            &route,
            split_request(&task, 100, Some(200), 200),
            StatusCode::BAD_REQUEST,
            "invalid_request",
        ),
        (
            &route,
            split_request(&task, 200, Some(100), 150),
            StatusCode::BAD_REQUEST,
            "invalid_request",
        ),
        (
            &route,
            invalid_later_id,
            StatusCode::BAD_REQUEST,
            "invalid_request",
        ),
        (
            &route,
            with_movement("later", &task),
            StatusCode::BAD_REQUEST,
            "invalid_request",
        ),
        (
            &route,
            with_movement("later", &other),
            StatusCode::CONFLICT,
            "worklog_overlap",
        ),
        (
            &route,
            with_movement("sideways", &other),
            StatusCode::BAD_REQUEST,
            "invalid_request",
        ),
        (
            &missing_route,
            split_request(&task, 100, Some(200), 150),
            StatusCode::NOT_FOUND,
            "not_found",
        ),
    ] {
        let (actual, body) = call(&router, Method::POST, uri, Some(merge(request, guard()))).await;
        assert_eq!(actual, status, "{body}");
        assert_eq!(body["code"], code, "{body}");
    }
    let stored = history_worklog(&router, &original).await.unwrap();
    assert_eq!(
        (stored["start"].clone(), stored["end"].clone()),
        (wire(at(100)), wire(at(200)))
    );
    let (_, history) = call(&router, Method::GET, "/v1/worklogs", None).await;
    assert_eq!(history["worklogs"].as_array().unwrap().len(), 2);
}

#[tokio::test]
async fn split_rejects_unusable_destinations_running_times_and_reused_request_ids() {
    let temp = TempDir::new().unwrap();
    let router = tracker_server::router_for_database(&temp.path().join("tracker.db")).unwrap();
    let task = create_fixture_task(&router, "Split task").await;
    let archived = create_fixture_task(&router, "Archived task").await;
    let destination = create_fixture_task(&router, "Destination").await;
    write(
        &router,
        Method::PATCH,
        &format!("/v1/tasks/{archived}"),
        json!({"action":"archive","occurred_at":wire(at(50))}),
    )
    .await;
    let original = completed_worklog(&router, &task, 100, 200).await;
    let route = format!("/v1/worklogs/{original}/split");
    let moving = |half: &str, destination: &str| {
        let mut request = split_request(&task, 100, Some(200), 150);
        request["movement"] = json!({"half":half,"destination_task_id":destination});
        request
    };
    let missing = Uuid::now_v7().to_string();

    for (request, status, code) in [
        (
            moving("earlier", &archived),
            StatusCode::BAD_REQUEST,
            "invalid_request",
        ),
        (
            moving("later", &missing),
            StatusCode::NOT_FOUND,
            "not_found",
        ),
    ] {
        let (actual, body) =
            call(&router, Method::POST, &route, Some(merge(request, guard()))).await;
        assert_eq!(actual, status, "{body}");
        assert_eq!(body["code"], code, "{body}");
    }

    let running = Uuid::now_v7().to_string();
    write(
        &router,
        Method::PUT,
        "/v1/tracking",
        json!({"task_id":task,"worklog_id":running,"expected_active":null,"occurred_at":wire(at(500))}),
    )
    .await;
    let mut at_now = split_request(&task, 500, None, 600);
    at_now["occurred_at"] = wire(at(600));
    let (status, body) = call(
        &router,
        Method::POST,
        &format!("/v1/worklogs/{running}/split"),
        Some(merge(at_now, guard())),
    )
    .await;
    assert_eq!(status, StatusCode::BAD_REQUEST, "{body}");

    let request_guard = guard();
    let first = merge(moving("earlier", &destination), request_guard.clone());
    let (status, body) = call(&router, Method::POST, &route, Some(first)).await;
    assert_eq!(status, StatusCode::OK, "{body}");
    let receipt: MutationDto = serde_json::from_value(body).unwrap();
    assert!(matches!(
        &receipt.result,
        MutationResultDto::WorklogSplit { earlier, later }
            if earlier.id == original && earlier.task_id == destination
                && later.task_id == task
    ));
    let reused = merge(split_request(&task, 100, Some(200), 120), request_guard);
    let (status, body) = call(&router, Method::POST, &route, Some(reused)).await;
    assert_eq!(status, StatusCode::CONFLICT, "{body}");
}

#[tokio::test]
async fn the_worklog_range_returns_overlapping_worklogs_with_their_tasks_and_normalized_bounds() {
    let directory = TempDir::new().unwrap();
    let database = directory.path().join("range.db");
    let outside = SqliteRepository::open(&database).unwrap();
    let mut archived = Task::create(TaskId::generate(), TaskName::new("Old").unwrap(), at(0));
    let running_task = Task::create(TaskId::generate(), TaskName::new("Now").unwrap(), at(0));
    outside.create_task(archived.clone()).unwrap();
    outside.create_task(running_task.clone()).unwrap();
    let before = tracker_domain::Worklog::new(
        tracker_domain::WorklogId::generate(),
        archived.id(),
        at(1),
        Some(at(10)),
    )
    .unwrap();
    let inside = tracker_domain::Worklog::new(
        tracker_domain::WorklogId::generate(),
        archived.id(),
        at(12),
        Some(at(15)),
    )
    .unwrap();
    let running = tracker_domain::Worklog::begin(
        tracker_domain::WorklogId::generate(),
        running_task.id(),
        at(20),
    );
    for worklog in [&before, &inside, &running] {
        outside.insert_worklog(worklog).unwrap();
    }
    outside.archive_task(archived.id(), at(16)).unwrap();
    archived.archive(at(16));
    let router = tracker_server::router_for_database(&database).unwrap();

    let uri =
        "/v1/state/worklog-range?from=1970-01-01T01:00:10.0000009%2B01:00&to=1970-01-01T00:00:30Z";
    let (status, body) = call(&router, Method::GET, uri, None).await;

    assert_eq!(status, StatusCode::OK, "{body}");
    let mut tasks = vec![
        tracker_protocol::TaskDto::from(&archived),
        tracker_protocol::TaskDto::from(&running_task),
    ];
    tasks.sort_by(|left, right| left.id.cmp(&right.id));
    assert_eq!(
        body,
        json!({
            "from": "1970-01-01T00:00:10Z",
            "to": "1970-01-01T00:00:30Z",
            "tasks": tasks,
            "worklogs": [
                tracker_protocol::WorklogDto::from(&inside),
                tracker_protocol::WorklogDto::from(&running),
            ],
            "projects": [],
        })
    );
}

#[tokio::test]
async fn the_worklog_range_rejects_missing_or_unknown_bounds() {
    let temp = TempDir::new().unwrap();
    let router = tracker_server::router_for_database(&temp.path().join("tracker.db")).unwrap();
    for uri in [
        "/v1/state/worklog-range?from=1970-01-01T00:00:10Z",
        "/v1/state/worklog-range?from=1970-01-01T00:00:10Z&to=later",
        "/v1/state/worklog-range?from=1970-01-01T00:00:10Z&to=1970-01-01T00:00:30Z&task_id=x",
    ] {
        let (status, body) = call(&router, Method::GET, uri, None).await;
        assert_eq!(status, StatusCode::BAD_REQUEST, "{uri}: {body}");
        assert_eq!(body["code"], "invalid_request");
    }
}
