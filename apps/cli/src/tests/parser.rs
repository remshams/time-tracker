use clap::Parser;

use crate::args::{Cli, Command, Tasks, end_timestamp, timestamp};

const ID: &str = "00000000-0000-7000-8000-000000000001";

#[test]
fn commands_parse_with_global_options_before_or_after_subcommands() {
    for arguments in [
        vec!["tt-cli", "--db", "test.db", "tasks", "list"],
        vec!["tt-cli", "tasks", "list", "--db", "test.db"],
        vec![
            "tt-cli",
            "--server",
            "http://127.0.0.1:8765",
            "tracking",
            "status",
        ],
    ] {
        assert!(Cli::try_parse_from(arguments).is_ok());
    }
    assert!(matches!(
        Cli::try_parse_from(["tt-cli", "tasks", "create", "Review build"])
            .unwrap()
            .command,
        Command::Tasks {
            command: Tasks::Create { .. }
        }
    ));
}

#[test]
fn malformed_arguments_and_missing_guards_are_rejected() {
    for arguments in [
        vec!["tt-cli"],
        vec!["tt-cli", "unknown"],
        vec![
            "tt-cli",
            "--db",
            "a.db",
            "--server",
            "http://localhost",
            "tasks",
            "list",
        ],
        vec!["tt-cli", "tasks", "list", "--state", "unknown"],
        vec!["tt-cli", "tasks", "get", "bad-id"],
        vec!["tt-cli", "tasks", "create", "Review", "--project", "Globex"],
        vec!["tt-cli", "tasks", "set-project", ID],
        vec!["tt-cli", "tasks", "set-project", ID, ID, "--none"],
        vec!["tt-cli", "projects", "rename", "Globex", "Globex Inc"],
        vec!["tt-cli", "tracking", "stop"],
        vec!["tt-cli", "tasks", "archive-inactive", "--preview", "{}"],
        vec!["tt-cli", "reports", "--start", "2026-01-01T00:00:00Z"],
        vec![
            "tt-cli",
            "reports",
            "today",
            "--from",
            "2026-01-01",
            "--to",
            "2026-01-02",
        ],
        vec![
            "tt-cli",
            "reports",
            "--from",
            "2026-02-30",
            "--to",
            "2026-03-01",
        ],
        vec!["tt-cli", "reports", "--timezone", "Bad/Zone"],
    ] {
        assert!(
            Cli::try_parse_from(&arguments).is_err(),
            "accepted {arguments:?}"
        );
    }
}

#[test]
fn timestamps_require_offsets_and_preserve_fractional_seconds() {
    let at = timestamp("2026-01-01T03:00:00.123456789+03:00").unwrap();
    assert_eq!(
        tracker_protocol::timestamp::format_with_offset(at),
        "2026-01-01T00:00:00.123456789+00:00"
    );
    assert!(timestamp("2026-01-01T03:00:00").is_err());
    assert!(timestamp("2026-01-01").is_err());
    assert_eq!(end_timestamp("running").unwrap().0, None);
    assert_eq!(
        end_timestamp("2026-01-01T03:00:00.123456789+03:00")
            .unwrap()
            .0,
        Some(at)
    );
    assert!(end_timestamp("null").is_err());
}

/// `--at` and the other timestamp options read strict RFC 3339: a `T`, `t`
/// or space between date and time, `Z` or an offset with a colon, and any
/// number of fraction digits, of which the first nine count.
#[test]
fn timestamp_options_read_strict_rfc3339() {
    let expected = timestamp("2026-01-01T00:00:00Z").unwrap();
    for text in [
        "2026-01-01t00:00:00z",
        "2026-01-01 00:00:00Z",
        "2026-01-01T00:00:00+00:00",
        "2026-01-01T00:00:00-00:00",
        "2025-12-31T19:00:00-05:00",
        "2026-01-01T00:00:00.000Z",
    ] {
        assert_eq!(timestamp(text).unwrap(), expected, "{text}");
    }
    assert_eq!(
        timestamp("2026-01-01T00:00:00.1234567891Z").unwrap(),
        timestamp("2026-01-01T00:00:00.123456789Z").unwrap()
    );
    for text in [
        "2026-01-01T03:00:00+0300",
        "2026-01-01T03:00:00+03",
        "-0001-01-01T00:00:00Z",
        "+002026-01-01T00:00:00Z",
        " 2026-01-01T00:00:00Z",
        "2026-1-01T00:00:00Z",
        "2026-01-01T00:00Z",
        "2026-01-01T00:00:00UTC",
    ] {
        assert!(timestamp(text).is_err(), "{text}");
    }
    assert_eq!(
        timestamp("now").unwrap_err(),
        "expected an RFC3339 timestamp with a UTC offset"
    );
}

/// Time zone names match exactly, so another letter case is no zone.
#[test]
fn time_zone_options_match_their_letter_case() {
    assert!(Cli::try_parse_from(["tt-cli", "reports", "--timezone", "Europe/Berlin"]).is_ok());
    assert!(Cli::try_parse_from(["tt-cli", "reports", "--timezone", "europe/berlin"]).is_err());
}

#[test]
fn help_is_a_successful_parse_display_with_all_command_groups() {
    let error = Cli::try_parse_from(["tt-cli", "--help"]).unwrap_err();
    assert!(!error.use_stderr());
    for word in [
        "tasks", "projects", "tracking", "worklogs", "reports", "--db", "--server",
    ] {
        assert!(error.to_string().contains(word));
    }
}

#[test]
fn every_command_and_option_has_help() {
    fn check(command: &clap::Command) {
        let name = command.get_name();
        assert!(
            command.get_about().is_some(),
            "Add a doc comment to `{name}` in args.rs. docs/cli.md doesn't describe single commands."
        );
        for option in command.get_opts() {
            assert!(
                option.get_help().is_some(),
                "Add a doc comment to --{} of `{name}` in args.rs. docs/cli.md doesn't describe single options.",
                option.get_id()
            );
        }
        command.get_subcommands().for_each(check);
    }
    check(&<Cli as clap::CommandFactory>::command());
}

#[test]
fn inline_and_file_json_inputs_use_the_same_parser() {
    let temp = tempfile::tempdir().unwrap();
    let path = temp.path().join("preview.json");
    std::fs::write(&path, r#"{"value": 1}"#).unwrap();
    assert_eq!(
        crate::read_json::<serde_json::Value>(&format!("@{}", path.display())).unwrap()["value"],
        1
    );
    assert!(crate::read_json::<serde_json::Value>("broken").is_err());
    assert!(crate::read_json::<serde_json::Value>("@/missing-preview-file").is_err());
}

#[test]
fn json_input_limit_accepts_exactly_one_mib_and_rejects_valid_json_above_it() {
    const LIMIT: usize = 1024 * 1024;
    let temp = tempfile::tempdir().unwrap();
    let path = temp.path().join("large.json");
    let boundary = format!("{{}}{}", " ".repeat(LIMIT - 2));
    assert_eq!(
        crate::read_json::<serde_json::Value>(&boundary).unwrap(),
        serde_json::json!({})
    );
    std::fs::write(&path, &boundary).unwrap();
    assert_eq!(
        crate::read_json::<serde_json::Value>(&format!("@{}", path.display())).unwrap(),
        serde_json::json!({})
    );
    let oversized = format!("{boundary} ");
    assert_eq!(
        crate::read_json::<serde_json::Value>(&oversized)
            .unwrap_err()
            .message,
        "JSON input exceeds 1 MiB"
    );
    std::fs::write(&path, oversized).unwrap();
    assert_eq!(
        crate::read_json::<serde_json::Value>(&format!("@{}", path.display()))
            .unwrap_err()
            .message,
        "JSON input exceeds 1 MiB"
    );
}

#[cfg(unix)]
#[test]
fn json_file_inputs_reject_fifos_and_directories_without_waiting_for_writers() {
    use std::os::unix::ffi::OsStrExt;
    let temp = tempfile::tempdir().unwrap();
    let path = temp.path().join("fifo");
    let c_path = std::ffi::CString::new(path.as_os_str().as_bytes()).unwrap();
    // SAFETY: c_path is a valid terminated path and the mode is a file permission mask.
    assert_eq!(unsafe { libc::mkfifo(c_path.as_ptr(), 0o600) }, 0);
    assert_eq!(
        crate::read_json::<serde_json::Value>(&format!("@{}", path.display()))
            .unwrap_err()
            .exit_code,
        2
    );
    assert_eq!(
        crate::read_json::<serde_json::Value>(&format!("@{}", temp.path().display()))
            .unwrap_err()
            .exit_code,
        2
    );
}

/// `--from` and `--to` read dates as chrono's `NaiveDate::from_str` did:
/// whitespace may surround each number, and the error names chrono's reason.
#[test]
fn report_dates_read_like_chrono() {
    let parse = |from: &str| {
        Cli::try_parse_from(["tt-cli", "reports", "--from", from, "--to", "2026-01-03"])
            .map(|cli| match cli.command {
                Command::Reports(report) => report.from,
                _ => None,
            })
            .map_err(|error| error.to_string())
    };
    for accepted in ["2026 - 01 - 02", " 2026-01-02", "2026-01-02 ", "2026-1-2"] {
        assert_eq!(
            parse(accepted),
            Ok(Some(jiff::civil::date(2026, 1, 2))),
            "{accepted:?}"
        );
    }
    for (refused, reason) in [
        ("2026-02-30", "input is out of range"),
        ("2026-13-01", "input is out of range"),
        ("2026-01", "premature end of input"),
        ("2026-01-02x", "trailing input"),
        ("", "premature end of input"),
        ("x", "input contains invalid characters"),
    ] {
        assert_eq!(
            parse(refused),
            Err(format!(
                "error: invalid value '{refused}' for '--from <FROM>': {reason}\n\n\
                 For more information, try '--help'.\n"
            )),
            "{refused:?}"
        );
    }
}
