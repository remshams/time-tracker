use axum::http::{Method, StatusCode};
use jiff::{SignedDuration, Timestamp};
use serde_json::json;
use tempfile::TempDir;
use tracker_domain::{Task, TaskId, TaskName};
use tracker_storage::SqliteRepository;

use crate::support::{assert_keys, at, call, wire};

/// SQLite and HTTP must reject the same range when truncation makes its bounds equal.
#[tokio::test]
async fn local_and_http_reports_reject_ranges_within_one_microsecond() {
    use tracker_application::{ApplicationError, TrackerApplication};

    let directory = TempDir::new().unwrap();
    let database = directory.path().join("precision.db");
    let mut application =
        TrackerApplication::load(SqliteRepository::open(&database).unwrap()).unwrap();
    let router = tracker_server::router_for_database(&database).unwrap();
    let start = Timestamp::new(100, 100).unwrap();
    let end = Timestamp::new(100, 900).unwrap();

    assert_eq!(
        application.report_totals(start, end, at(200)),
        Err(ApplicationError::InvalidReportRange)
    );
    assert_eq!(
        application.task_list_report_totals(start, end, at(200)),
        Err(ApplicationError::InvalidReportRange)
    );
    let (status, body) = call(
        &router,
        Method::GET,
        "/v1/reports/task-totals?start=1970-01-01T00:01:40.000000100Z&end=1970-01-01T00:01:40.000000900Z&now=1970-01-01T00:03:20Z",
        None,
    )
    .await;
    assert_eq!(status, StatusCode::BAD_REQUEST, "{body}");
    assert_eq!(body["code"], "invalid_request");
}

#[tokio::test]
async fn reports_echo_normalized_times_and_include_archived_and_running_work_without_metadata() {
    let directory = TempDir::new().unwrap();
    let database = directory.path().join("totals.db");
    let outside = SqliteRepository::open(&database).unwrap();
    let mut completed_task = Task::create(
        TaskId::generate(),
        TaskName::new("Completed project").unwrap(),
        at(0),
    );
    let running_task = Task::create(
        TaskId::generate(),
        TaskName::new("Running project").unwrap(),
        at(1),
    );
    outside.create_task(completed_task.clone()).unwrap();
    outside.create_task(running_task.clone()).unwrap();
    let completed = tracker_domain::Worklog::new(
        tracker_domain::WorklogId::generate(),
        completed_task.id(),
        at(5),
        Some(at(15)),
    )
    .unwrap();
    let running = tracker_domain::Worklog::begin(
        tracker_domain::WorklogId::generate(),
        running_task.id(),
        at(20),
    );
    outside.insert_worklog(&completed).unwrap();
    outside.archive_task(completed_task.id(), at(20)).unwrap();
    completed_task.archive(at(20));
    outside.insert_worklog(&running).unwrap();
    let router = tracker_server::router_for_database(&database).unwrap();
    let uri = "/v1/reports/task-totals?start=1970-01-01T01:00:10%2B01:00&end=1970-01-01T01:00:30%2B01:00&now=1970-01-01T01:00:22.123456789%2B01:00";
    let (status, report) = call(&router, Method::GET, uri, None).await;
    assert_eq!(status, StatusCode::OK, "{report}");
    assert_keys(&report, &["start", "end", "now", "rows", "total_us"]);
    assert_eq!(report["start"], wire(at(10)));
    assert_eq!(report["end"], wire(at(30)));
    assert_eq!(
        report["now"],
        wire(at(22) + SignedDuration::from_micros(123456))
    );
    assert_eq!(report["total_us"], 7_123_456);
    let rows = report["rows"].as_array().unwrap();
    assert_eq!(rows.len(), 2);
    for row in rows {
        assert_keys(row, &["task_id", "duration_us"]);
    }
    assert_eq!(
        rows[0],
        json!({"task_id": completed_task.id().to_string(), "duration_us": 5_000_000})
    );
    assert_eq!(
        rows[1],
        json!({"task_id": running_task.id().to_string(), "duration_us": 2_123_456})
    );
    let aggregate_uri = uri.replace("/v1/reports/task-totals", "/v1/state/daily-overview");
    let (status, aggregate) = call(&router, Method::GET, &aggregate_uri, None).await;
    assert_eq!(status, StatusCode::OK, "{aggregate}");
    let overview: tracker_protocol::DailyOverviewDto =
        serde_json::from_value(aggregate.clone()).unwrap();
    assert_eq!(serde_json::to_value(&overview.totals).unwrap(), report);
    assert_eq!(overview.tasks.len(), 2);
    assert!(
        overview
            .tasks
            .iter()
            .any(|task| task.id == completed_task.id().to_string() && task.archived)
    );
    assert_eq!(
        overview.active_worklog.as_ref().unwrap().id,
        running.id().to_string()
    );
    assert_eq!(
        overview
            .tasks
            .iter()
            .find(|task| task.id == running_task.id().to_string())
            .unwrap()
            .latest_work_start,
        Some(at(20))
    );
    assert_keys(
        &aggregate,
        &[
            "tasks",
            "active_worklog",
            "projects",
            "start",
            "end",
            "now",
            "rows",
            "total_us",
        ],
    );
    let (status, early) = call(&router, Method::GET, "/v1/reports/task-totals?start=1970-01-01T00:00:00Z&end=1970-01-01T00:00:30Z&now=1970-01-01T00:00:10Z", None).await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(
        early["rows"],
        json!([{"task_id": completed_task.id().to_string(), "duration_us": 10_000_000}])
    );
    let (status, empty) = call(&router, Method::GET, "/v1/reports/task-totals?start=1970-01-01T00:01:00Z&end=1970-01-01T00:02:00Z&now=1970-01-01T00:00:10Z", None).await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(empty["rows"], json!([]));
    assert_eq!(empty["total_us"], 0);
}
