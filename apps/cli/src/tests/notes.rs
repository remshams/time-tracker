use serde_json::json;

use super::{T0, command};

const NOON: &str = "2026-01-01T12:00:00Z";

#[test]
fn notes_are_set_read_replaced_and_deleted_for_a_day() {
    let temp = tempfile::tempdir().unwrap();
    let path = temp.path().join("tt.db");
    let task = command(&path, T0, &["tasks", "create", "Review"]).unwrap();
    let id = task["id"].as_str().unwrap();
    let day = ["--date", "2026-01-01", "--timezone", "UTC"];
    let with_day = |arguments: &[&str]| -> Vec<String> {
        arguments
            .iter()
            .chain(day.iter())
            .map(|value| (*value).to_owned())
            .collect()
    };
    let run = |arguments: Vec<String>| {
        let arguments: Vec<&str> = arguments.iter().map(String::as_str).collect();
        command(&path, NOON, &arguments)
    };

    assert_eq!(
        run(with_day(&["notes", "get"])).unwrap(),
        json!({"date": "2026-01-01", "notes": []})
    );
    assert_eq!(
        run(with_day(&["notes", "set", id, " Reviewed\r\nShipped "])).unwrap(),
        json!({"task_id": id, "date": "2026-01-01", "text": "Reviewed\nShipped"})
    );
    // Without --expected the current note is read and used as the reviewed text.
    assert_eq!(
        run(with_day(&["notes", "set", id, "Second"])).unwrap()["text"],
        "Second"
    );
    assert_eq!(
        run(with_day(&["notes", "get"])).unwrap(),
        json!({"date": "2026-01-01", "notes": [{"task_id": id, "text": "Second"}]})
    );
    let stale = run(with_day(&[
        "notes",
        "set",
        id,
        "Mine",
        "--expected",
        "First",
    ]))
    .unwrap_err();
    assert_eq!(stale.code, "daily_note_changed");
    assert_eq!(stale.exit_code, 3);
    assert_eq!(
        run(with_day(&["notes", "set", id, "", "--expected", "Second"])).unwrap(),
        json!({"task_id": id, "date": "2026-01-01", "text": null})
    );
    assert_eq!(
        run(with_day(&["notes", "get"])).unwrap()["notes"],
        json!([])
    );
}

#[test]
fn the_default_day_is_today_in_the_timezone_and_future_days_are_rejected() {
    let temp = tempfile::tempdir().unwrap();
    let path = temp.path().join("tt.db");
    let task = command(&path, T0, &["tasks", "create", "Review"]).unwrap();
    let id = task["id"].as_str().unwrap();
    // 23:30 UTC on 1 January is already 2 January in Berlin.
    let late = "2026-01-01T23:30:00Z";
    let saved = command(
        &path,
        late,
        &["notes", "set", id, "x", "--timezone", "Europe/Berlin"],
    )
    .unwrap();
    assert_eq!(saved["date"], "2026-01-02");
    assert_eq!(
        command(&path, late, &["notes", "get", "--timezone", "UTC"]).unwrap()["date"],
        "2026-01-01"
    );
    for timezone in ["UTC", "Europe/Berlin"] {
        let error = command(
            &path,
            late,
            &[
                "notes",
                "set",
                id,
                "x",
                "--date",
                "2026-01-03",
                "--timezone",
                timezone,
            ],
        )
        .unwrap_err();
        assert_eq!(error.code, "invalid_input");
        assert_eq!(error.message, "notes cannot be written for future days");
    }
    // Berlin's today is 2 January, so a note for that day can be written there.
    assert!(
        command(
            &path,
            late,
            &[
                "notes",
                "set",
                id,
                "y",
                "--date",
                "2026-01-02",
                "--timezone",
                "Europe/Berlin"
            ],
        )
        .is_ok()
    );
    assert_eq!(
        command(
            &path,
            late,
            &["notes", "get", "--date", "2026-01-03", "--timezone", "UTC"]
        )
        .unwrap(),
        serde_json::json!({"date": "2026-01-03", "notes": []})
    );
    assert!(
        command(
            &path,
            late,
            &["notes", "get", "--date", "2025-12-31", "--timezone", "UTC"]
        )
        .is_ok()
    );
}

#[test]
fn invalid_note_text_is_rejected_before_the_database_is_opened() {
    let temp = tempfile::tempdir().unwrap();
    let path = temp.path().join("tt.db");
    let id = "00000000-0000-7000-8000-000000000001";
    let too_long = "x".repeat(2001);
    for arguments in [
        vec!["notes", "set", id, too_long.as_str()],
        vec!["notes", "set", id, "a\u{1b}b"],
        vec!["notes", "set", id, "x", "--expected", "a\u{1b}b"],
    ] {
        let error = command(&path, T0, &arguments).unwrap_err();
        assert_eq!(error.code, "invalid_input", "{arguments:?}");
        assert_eq!(error.exit_code, 2);
    }
    assert!(!path.exists());
    let missing = command(&path, T0, &["notes", "set", id, "x"]).unwrap_err();
    assert_eq!(missing.code, "operation_failed");
    assert_eq!(missing.message, "Task not found");
}

#[test]
fn dates_outside_the_padded_form_are_rejected_by_the_parser() {
    use clap::Parser;
    for date in ["+10000-01-01", "-0001-06-01", "2026-1-02"] {
        let parsed = crate::Cli::try_parse_from(["tt-cli", "notes", "get", "--date", date]);
        assert!(parsed.is_err(), "{date}");
    }
}

#[test]
fn note_text_and_the_reviewed_text_may_start_with_a_hyphen() {
    let temp = tempfile::tempdir().unwrap();
    let path = temp.path().join("tt.db");
    let task = command(&path, T0, &["tasks", "create", "Review"]).unwrap();
    let id = task["id"].as_str().unwrap();
    let day = ["--date", "2026-01-01", "--timezone", "UTC"];
    let mut first = vec!["notes", "set", id, "- fixed the bug"];
    first.extend(day);
    assert_eq!(
        command(&path, NOON, &first).unwrap()["text"],
        "- fixed the bug"
    );
    let mut second = vec![
        "notes",
        "set",
        id,
        "- shipped",
        "--expected",
        "- fixed the bug",
    ];
    second.extend(day);
    assert_eq!(command(&path, NOON, &second).unwrap()["text"], "- shipped");
}
