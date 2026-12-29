use std::path::Path;

use super::*;
use crate::test_support::*;
use tracker_domain::{Project, ProjectId, ProjectName, Task, Worklog};

const WRITE: &str = "00000000-0000-7000-8000-000000000001";
const REVIEW: &str = "00000000-0000-7000-8000-000000000002";
const ACME: &str = "00000000-0000-7000-8000-000000000003";
const LATE: &str = "00000000-0000-7000-8000-00000000000a";
const MORNING: &str = "00000000-0000-7000-8000-00000000000b";

fn utc(text: &str) -> Timestamp {
    text.parse().unwrap()
}

/// Writes two tasks to a new database: "Write", archived this morning, with
/// a worklog from 23:30 yesterday to 00:30 today in Berlin, and "Review",
/// running since 08:00 in the project "Acme".
fn seed(path: &Path) {
    let repository = SqliteRepository::open(path).unwrap();
    let created = utc("2026-12-01T00:00:00Z");
    let write = Task::create(
        WRITE.parse().unwrap(),
        TaskName::new("Write").unwrap(),
        created,
    );
    let acme = Project::create(
        ACME.parse::<ProjectId>().unwrap(),
        ProjectName::new("Acme").unwrap(),
        created,
    );
    repository.create_project(&acme).unwrap();
    let review = Task::create_in_project(
        REVIEW.parse().unwrap(),
        TaskName::new("Review").unwrap(),
        Some(acme.id()),
        created,
    );
    repository.create_task(write.clone()).unwrap();
    repository.create_task(review.clone()).unwrap();
    let late = Worklog::new(
        LATE.parse().unwrap(),
        write.id(),
        utc("2026-12-08T22:30:00Z"),
        Some(utc("2026-12-08T23:30:00Z")),
    )
    .unwrap();
    repository.insert_worklog(&late).unwrap();
    repository
        .archive_task(write.id(), utc("2026-12-09T06:00:00Z"))
        .unwrap();
    repository
        .insert_worklog(&Worklog::begin(
            MORNING.parse().unwrap(),
            review.id(),
            utc("2026-12-09T07:00:00Z"),
        ))
        .unwrap();
}

fn overview(bridge: *mut Bridge, time_zone: Option<&str>, now: Option<&str>) -> Value {
    let time_zone = time_zone.map(|text| CString::new(text).unwrap());
    let now = now.map(|text| CString::new(text).unwrap());
    let optional =
        |value: &Option<CString>| value.as_ref().map_or(ptr::null(), |text| text.as_ptr());
    // SAFETY: The bridge is live or null, and the strings stay live for the call.
    response(unsafe { tt_bridge_day_overview(bridge, optional(&time_zone), optional(&now)) })
}

fn berlin_noon(bridge: &mut Bridge) -> Value {
    overview(bridge, Some("Europe/Berlin"), Some("2026-12-09T11:00:00Z"))
}

fn empty_day(date: &str) -> Value {
    json!({
        "date": date,
        "totalSeconds": 0,
        "trackedSeconds": 0,
        "untrackedSeconds": 0,
        "firstStart": null,
        "lastEnd": null,
        "axis": { "startHour": 8, "endHour": 18 },
        "segments": [],
        "gaps": [],
        "taskTotals": [],
        "projectTotals": [],
    })
}

fn expected_overview() -> Value {
    let write =
        json!({ "taskId": WRITE, "taskName": "Write", "taskArchived": true, "projectId": null });
    let review =
        json!({ "taskId": REVIEW, "taskName": "Review", "taskArchived": false, "projectId": ACME });
    let with = |task: &Value, fields: Value| {
        let mut merged = task.clone();
        merged
            .as_object_mut()
            .unwrap()
            .extend(fields.as_object().unwrap().clone());
        merged
    };
    let mut days: Vec<Value> = ["03", "04", "05", "06", "07"]
        .iter()
        .map(|day| empty_day(&format!("2026-12-{day}")))
        .collect();
    days.push(json!({
        "date": "2026-12-08",
        "totalSeconds": 1800,
        "trackedSeconds": 1800,
        "untrackedSeconds": 0,
        "firstStart": "2026-12-08T22:30:00.000000Z",
        "lastEnd": "2026-12-08T23:00:00.000000Z",
        "axis": { "startHour": 8, "endHour": 24 },
        "segments": [with(&write, json!({
            "worklogId": LATE,
            "key": format!("{LATE}@2026-12-08"),
            "start": "2026-12-08T22:30:00.000000Z",
            "end": "2026-12-08T23:00:00.000000Z",
            "worklogStart": "2026-12-08T22:30:00.000000Z",
            "worklogEnd": "2026-12-08T23:30:00.000000Z",
            "startHour": 23.5,
            "endHour": 24.0,
            "seconds": 1800,
            "offsetSeconds": 0,
            "continuesBefore": false,
            "continuesAfter": true,
            "running": false,
        }))],
        "gaps": [],
        "taskTotals": [with(&write, json!({ "seconds": 1800 }))],
        "projectTotals": [{ "projectId": null, "seconds": 1800 }],
    }));
    days.push(json!({
        "date": "2026-12-09",
        "totalSeconds": 16200,
        "trackedSeconds": 16200,
        "untrackedSeconds": 27000,
        "firstStart": "2026-12-08T23:00:00.000000Z",
        "lastEnd": "2026-12-09T11:00:00.000000Z",
        "axis": { "startHour": 0, "endHour": 18 },
        "segments": [
            with(&write, json!({
                "worklogId": LATE,
                "key": format!("{LATE}@2026-12-09"),
                "start": "2026-12-08T23:00:00.000000Z",
                "end": "2026-12-08T23:30:00.000000Z",
                "worklogStart": "2026-12-08T22:30:00.000000Z",
                "worklogEnd": "2026-12-08T23:30:00.000000Z",
                "startHour": 0.0,
                "endHour": 0.5,
                "seconds": 1800,
                "offsetSeconds": 1800,
                "continuesBefore": true,
                "continuesAfter": false,
                "running": false,
            })),
            with(&review, json!({
                "worklogId": MORNING,
                "key": format!("{MORNING}@2026-12-09"),
                "start": "2026-12-09T07:00:00.000000Z",
                "end": "2026-12-09T11:00:00.000000Z",
                "worklogStart": "2026-12-09T07:00:00.000000Z",
                "worklogEnd": null,
                "startHour": 8.0,
                "endHour": 12.0,
                "seconds": 14400,
                "offsetSeconds": 0,
                "continuesBefore": false,
                "continuesAfter": false,
                "running": true,
            })),
        ],
        "gaps": [{
            "start": "2026-12-08T23:30:00.000000Z",
            "end": "2026-12-09T07:00:00.000000Z",
            "startHour": 0.5,
            "endHour": 8.0,
            "seconds": 27000,
        }],
        "taskTotals": [
            with(&review, json!({ "seconds": 14400 })),
            with(&write, json!({ "seconds": 1800 })),
        ],
        "projectTotals": [
            { "projectId": ACME, "seconds": 14400 },
            { "projectId": null, "seconds": 1800 },
        ],
    }));
    json!({ "data": { "days": days } })
}

#[test]
fn a_local_overview_returns_seven_days_with_segments_gaps_and_totals() {
    let directory = tempfile::tempdir().unwrap();
    let path = directory.path().join("overview.db");
    seed(&path);
    let mut bridge = open_at(&path).unwrap();

    assert_eq!(berlin_noon(&mut bridge), expected_overview());
}

#[test]
fn a_remote_overview_matches_the_local_one() {
    let directory = tempfile::tempdir().unwrap();
    let path = directory.path().join("server.db");
    seed(&path);
    let server = Server::start(tracker_server::router_for_database(&path).unwrap());
    let mut bridge = server.client();

    assert_eq!(berlin_noon(&mut bridge), expected_overview());
}

#[test]
fn an_unreachable_or_misbehaving_server_keeps_its_failure_kind() {
    let mut server = FixtureServer::start();
    let mut bridge = server.client();
    server.stop();
    let offline = berlin_noon(&mut bridge);
    assert_eq!(offline["kind"], "unavailable", "{offline}");
    assert_eq!(offline["uncertain"], false);

    let wrong_bounds = Server::start(healthy_router().route(
        "/v1/state/worklog-range",
        axum::routing::get(|| async {
            axum::Json(json!({
                "from": "1999-01-01T00:00:00Z",
                "to": "1999-01-02T00:00:00Z",
                "tasks": [],
                "worklogs": [],
            }))
        }),
    ));
    let mut bridge = wrong_bounds.client();
    let result = berlin_noon(&mut bridge);
    assert_eq!(result["kind"], "protocol", "{result}");

    let rejected = Server::start(healthy_router().route(
        "/v1/state/worklog-range",
        axum::routing::get(|| async {
            (
                axum::http::StatusCode::BAD_REQUEST,
                axum::Json(json!({ "code": "invalid_request", "message": "Bad range" })),
            )
        }),
    ));
    let mut bridge = rejected.client();
    assert_eq!(
        berlin_noon(&mut bridge),
        json!({ "error": "Bad range", "kind": "general", "uncertain": false })
    );
}

#[test]
fn invalid_arguments_name_the_bad_value() {
    let directory = tempfile::tempdir().unwrap();
    let mut bridge = open_fixture(&directory.path().join("overview.db")).unwrap();
    let noon = Some("2026-12-09T11:00:00Z");
    for (time_zone, now, message) in [
        (None, noon, "Invalid time zone"),
        (Some("Mars/Base"), noon, "Invalid time zone"),
        (Some("Europe/Berlin"), None, "Invalid current time"),
        (Some("Europe/Berlin"), Some("noon"), "Invalid current time"),
        (
            Some("Asia/Tokyo"),
            Some("9999-12-30T22:00:00Z"),
            "A timestamp has no local date in this time zone",
        ),
        (
            Some("Asia/Tokyo"),
            Some("+262142-12-31T23:59:59Z"),
            "Invalid current time",
        ),
    ] {
        let result = overview(&mut bridge, time_zone, now);
        assert_eq!(result["error"], json!(message), "{result}");
        assert_eq!(result["kind"], "general");
    }
    assert_eq!(
        overview(ptr::null_mut(), Some("Europe/Berlin"), noon)["error"],
        "Database is not open"
    );
}
