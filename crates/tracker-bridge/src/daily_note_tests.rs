use super::*;
use crate::test_support::*;

fn c(value: &str) -> CString {
    CString::new(value).unwrap()
}

fn notes(bridge: &mut Bridge, date: &str) -> Value {
    let date = c(date);
    // SAFETY: The bridge and the string remain live, with exclusive bridge access.
    response(unsafe { tt_bridge_daily_notes(bridge, date.as_ptr()) })
}

fn save(
    bridge: &mut Bridge,
    task: &str,
    date: &str,
    expected: Option<&str>,
    text: Option<&str>,
) -> Value {
    let task = c(task);
    let date = c(date);
    let expected = expected.map(c);
    let text = text.map(c);
    let occurred_at = c(&timestamp(at(1_000)));
    let optional =
        |value: &Option<CString>| value.as_ref().map_or(ptr::null(), |text| text.as_ptr());
    // SAFETY: The bridge and all strings remain live, with exclusive bridge access.
    response(unsafe {
        tt_bridge_save_daily_note_at(
            bridge,
            task.as_ptr(),
            date.as_ptr(),
            optional(&expected),
            optional(&text),
            occurred_at.as_ptr(),
        )
    })
}

fn first_task(bridge: &Bridge) -> String {
    bridge.application.tasks(TaskOrdering::default())[0]
        .task
        .id()
        .to_string()
}

#[test]
fn local_notes_are_saved_read_and_deleted() {
    let directory = tempfile::tempdir().unwrap();
    let mut bridge = open_fixture(&directory.path().join("notes.db")).unwrap();
    let task = first_task(&bridge);

    let saved = save(
        &mut bridge,
        &task,
        "2026-12-02",
        None,
        Some(" Reviewed\r\nShipped "),
    );
    assert_eq!(
        saved,
        json!({"data": {"taskId": task, "date": "2026-12-02", "text": "Reviewed\nShipped"}})
    );
    assert_eq!(
        notes(&mut bridge, "2026-12-02"),
        json!({"data": [{"taskId": task, "date": "2026-12-02", "text": "Reviewed\nShipped"}]})
    );
    assert_eq!(notes(&mut bridge, "2026-12-03"), json!({"data": []}));

    let deleted = save(
        &mut bridge,
        &task,
        "2026-12-02",
        Some("Reviewed\nShipped"),
        Some("  "),
    );
    assert_eq!(
        deleted,
        json!({"data": {"taskId": task, "date": "2026-12-02", "text": null}})
    );
    assert_eq!(notes(&mut bridge, "2026-12-02"), json!({"data": []}));
    assert_eq!(
        save(&mut bridge, &task, "2026-12-02", Some(""), None)["data"]["text"],
        Value::Null
    );
}

#[test]
fn a_stale_local_save_reports_a_changed_note() {
    let directory = tempfile::tempdir().unwrap();
    let mut bridge = open_fixture(&directory.path().join("notes.db")).unwrap();
    let task = first_task(&bridge);
    save(&mut bridge, &task, "2026-12-02", None, Some("Other window"));

    let result = save(&mut bridge, &task, "2026-12-02", None, Some("Mine"));

    assert_eq!(
        result,
        json!({
            "error": "Daily note changed in another client",
            "kind": "note_changed",
            "uncertain": false,
            "requiresRefresh": false,
        })
    );
}

#[test]
fn invalid_note_arguments_are_rejected_before_any_write() {
    let directory = tempfile::tempdir().unwrap();
    let mut bridge = open_fixture(&directory.path().join("notes.db")).unwrap();
    let task = first_task(&bridge);
    let too_long = "x".repeat(2001);
    let cases = [
        (
            "not-a-task",
            "2026-12-02",
            None,
            Some("x"),
            "Invalid task ID",
        ),
        (
            task.as_str(),
            "2026-12-2",
            None,
            Some("x"),
            "Invalid note date",
        ),
        (
            task.as_str(),
            "2026-12-02",
            None,
            Some(too_long.as_str()),
            "daily note must be at most 2000 characters",
        ),
        (
            task.as_str(),
            "2026-12-02",
            Some("a\u{1b}b"),
            Some("x"),
            "daily note must not contain control characters",
        ),
    ];
    for (task_id, date, expected, text, message) in cases {
        let result = save(&mut bridge, task_id, date, expected, text);
        assert_eq!(result["error"], message, "{result}");
    }
    assert_eq!(
        notes(&mut bridge, "2026-12-x")["error"],
        "Invalid note date"
    );
    // SAFETY: Null arguments are allowed and reported as invalid.
    let missing = response(unsafe { tt_bridge_daily_notes(&mut bridge, ptr::null()) });
    assert_eq!(missing["error"], "Invalid note date");
    assert_eq!(notes(&mut bridge, "2026-12-02"), json!({"data": []}));
    let unknown = save(
        &mut bridge,
        &TaskId::generate().to_string(),
        "2026-12-02",
        None,
        Some("x"),
    );
    assert_eq!(unknown["error"], "Task not found");
    assert_eq!(unknown["kind"], "general");
}

#[test]
fn a_closed_bridge_reports_that_the_database_is_not_open() {
    let date = c("2026-12-02");
    // SAFETY: A null bridge is reported without being dereferenced.
    let result = response(unsafe { tt_bridge_daily_notes(ptr::null_mut(), date.as_ptr()) });
    assert_eq!(result["error"], "Database is not open");
}

#[test]
fn remote_notes_round_trip_and_report_conflicts_without_blocking_other_writes() {
    let server = FixtureServer::start();
    let mut bridge = server.client();
    let mut other = server.client();
    let task = first_task(&bridge);

    save(&mut bridge, &task, "2026-12-02", None, Some("Reviewed"));
    assert_eq!(
        notes(&mut other, "2026-12-02")["data"][0]["text"],
        "Reviewed"
    );
    save(
        &mut other,
        &task,
        "2026-12-02",
        Some("Reviewed"),
        Some("Other"),
    );

    let conflict = save(&mut bridge, &task, "2026-12-02", Some("Reviewed"), None);
    assert_eq!(conflict["kind"], "note_changed", "{conflict}");
    assert_eq!(conflict["uncertain"], false);
    assert_eq!(conflict["requiresRefresh"], false);
    let id = c(&task);
    let name = c(&cached_task_name(&bridge.application, task.parse().unwrap()).to_string());
    let renamed_to = c("Renamed after a note conflict");
    let occurred_at = c(&timestamp(at(2_000)));
    // SAFETY: The bridge and all strings remain live, with exclusive bridge access.
    let renamed = response(unsafe {
        tt_bridge_rename_task_with_expected_name_at(
            &mut bridge,
            id.as_ptr(),
            name.as_ptr(),
            renamed_to.as_ptr(),
            occurred_at.as_ptr(),
        )
    });
    assert!(renamed.get("error").is_none(), "{renamed}");
    let saved = save(
        &mut bridge,
        &task,
        "2026-12-02",
        Some("Other"),
        Some("Mine"),
    );
    assert_eq!(saved["data"]["text"], "Mine", "{saved}");
}

#[test]
fn an_unreachable_server_makes_a_note_save_uncertain() {
    let mut server = FixtureServer::start();
    let mut bridge = server.client();
    let task = first_task(&bridge);
    server.stop();

    let read = notes(&mut bridge, "2026-12-02");
    assert_eq!(read["kind"], "unavailable", "{read}");
    assert_eq!(read["uncertain"], false);
    assert_eq!(read["requiresRefresh"], true);
    let result = save(&mut bridge, &task, "2026-12-02", None, Some("x"));
    assert_eq!(result["kind"], "unavailable", "{result}");
}

#[test]
fn an_old_server_reports_daily_notes_as_unsupported() {
    let server = Server::start(healthy_router());
    let mut bridge = server.client();
    let result = notes(&mut bridge, "2026-12-02");
    assert_eq!(
        result["error"], "The tracker server doesn't support this command. Update the server.",
        "{result}"
    );
    assert_eq!(result["kind"], "general");
}

#[test]
fn an_invalid_note_response_keeps_writes_gated_after_a_connection_check() {
    let directory = tempfile::tempdir().unwrap();
    let path = directory.path().join("server.db");
    drop(open_fixture(&path).unwrap());
    // The real server, except that daily notes come back for the wrong date.
    let router =
        tracker_server::router_for_database(&path)
            .unwrap()
            .layer(axum::middleware::from_fn(
                |request: axum::extract::Request, next: axum::middleware::Next| async move {
                    if request.uri().path().starts_with("/v1/daily-notes/") {
                        use axum::response::IntoResponse;
                        return axum::Json(json!({"date": "1999-01-01", "notes": []}))
                            .into_response();
                    }
                    next.run(request).await
                },
            ));
    let server = Server::start(router);
    let mut bridge = server.client();
    // SAFETY: The bridge is live and uniquely accessed.
    let loaded = response(unsafe { tt_bridge_refresh_resources(&mut bridge) });
    assert!(loaded.get("error").is_none(), "{loaded}");

    let read = notes(&mut bridge, "2026-12-02");
    assert_eq!(read["kind"], "protocol", "{read}");
    // SAFETY: The bridge is live and uniquely accessed.
    let reconnected = response(unsafe { tt_bridge_check_connection(&mut bridge) });
    assert!(reconnected.get("error").is_none(), "{reconnected}");

    let name = c("Blocked");
    let at = c(&timestamp(at(1_000)));
    // SAFETY: The bridge and both strings remain live, with exclusive bridge access.
    let created =
        response(unsafe { tt_bridge_create_task_at(&mut bridge, name.as_ptr(), at.as_ptr()) });
    assert_eq!(
        created["error"], "Refresh server state before changing tracker state",
        "{created}"
    );
}
