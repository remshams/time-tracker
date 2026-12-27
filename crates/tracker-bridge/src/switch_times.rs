use std::ffi::c_char;

use jiff::Timestamp;
use jiff::tz::TimeZone;
use serde::{Deserialize, Serialize};
use tracker_application::switch_times::{
    FALLBACK_INTERVAL, SwitchTimeInterval, SwitchTimeLimits, SwitchTimeProblem, read_switch_time,
    suggest_switch_times,
};

use crate::failure::BridgeError;
use crate::ffi::{parse, timestamp, with_request};

#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct SwitchTimesRequest {
    running_start: String,
    running_task_name: String,
    task_name: String,
    task_end: Option<String>,
    now: String,
    time_zone: String,
    interval_minutes: u32,
    typed: Option<String>,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct SwitchTimesJson {
    suggestions: Vec<SuggestionJson>,
    preselected: Option<usize>,
    typed_at: Option<String>,
    problem: Option<&'static str>,
    message: Option<String>,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct SuggestionJson {
    at: String,
    minutes_ago: i64,
}

fn switch_times(request: SwitchTimesRequest) -> Result<SwitchTimesJson, BridgeError> {
    let running_start: Timestamp =
        parse(&request.running_start, "Invalid running start timestamp")?;
    let task_end: Option<Timestamp> = request
        .task_end
        .as_deref()
        .map(|end| parse(end, "Invalid task end timestamp"))
        .transpose()?;
    let limits = SwitchTimeLimits::new(running_start, task_end);
    let now: Timestamp = parse(&request.now, "Invalid current time")?;
    let timezone: TimeZone = parse(&request.time_zone, "Invalid time zone")?;
    let interval = SwitchTimeInterval::from_minutes(request.interval_minutes).ok_or_else(|| {
        BridgeError::from("The interval must be 5, 10, 15 or 30 minutes".to_owned())
    })?;
    let suggested = suggest_switch_times(limits, now, &timezone, interval);
    let suggestions = suggested
        .times
        .iter()
        .map(|&at| SuggestionJson {
            at: timestamp(at),
            minutes_ago: now.duration_since(at).as_mins(),
        })
        .collect::<Vec<_>>();
    let typed = request
        .typed
        .as_deref()
        .filter(|text| !text.trim().is_empty());
    let (typed_at, problem) = match typed {
        Some(text) => match read_switch_time(text, limits, now, &timezone) {
            Ok(at) => (Some(timestamp(at)), None),
            Err(problem) => (
                None,
                Some(typed_problem(problem, &request, running_start, &timezone)),
            ),
        },
        None if suggestions.is_empty() => {
            let message = no_suggestions(&request, running_start, task_end, &timezone);
            (None, Some(("noSuggestions", message)))
        }
        None => (None, None),
    };
    let (problem, message) = problem.unzip();
    Ok(SwitchTimesJson {
        suggestions,
        preselected: suggested.preselected,
        typed_at,
        problem,
        message,
    })
}

/// The message for an empty list: the later of the two limits leaves no mark.
fn no_suggestions(
    request: &SwitchTimesRequest,
    running_start: Timestamp,
    task_end: Option<Timestamp>,
    timezone: &TimeZone,
) -> String {
    let minutes = FALLBACK_INTERVAL.minutes();
    match task_end.filter(|end| *end > running_start) {
        Some(end) => format!(
            "{} was tracked until {}, less than {minutes} minutes ago.",
            request.task_name,
            clock(end, timezone)
        ),
        None => format!(
            "{} started less than {minutes} minutes ago.",
            request.running_task_name
        ),
    }
}

/// The stable kind a client can match on, and an English message to show.
fn typed_problem(
    problem: SwitchTimeProblem,
    request: &SwitchTimesRequest,
    running_start: Timestamp,
    timezone: &TimeZone,
) -> (&'static str, String) {
    match problem {
        SwitchTimeProblem::Unreadable => (
            "unreadable",
            "Type a time like 9:45, or -15 for 15 minutes ago.".to_owned(),
        ),
        SwitchTimeProblem::Skipped => (
            "skipped",
            "This time doesn't exist today because the clocks change.".to_owned(),
        ),
        SwitchTimeProblem::InFuture => ("inFuture", "That time is still ahead.".to_owned()),
        SwitchTimeProblem::NotAfterStart => (
            "notAfterStart",
            format!(
                "{} started at {}. Pick a later time.",
                request.running_task_name,
                clock(running_start, timezone)
            ),
        ),
        SwitchTimeProblem::OverlapsTask { task_end } => (
            "overlapsTask",
            format!(
                "{} was tracked until {}. Pick a later time.",
                request.task_name,
                clock(task_end, timezone)
            ),
        ),
    }
}

/// The local wall-clock time, such as "09:05".
fn clock(at: Timestamp, timezone: &TimeZone) -> String {
    let local = timezone.to_datetime(at);
    format!("{:02}:{:02}", local.hour(), local.minute())
}

/// Suggests and reads the times a backdated switch can happen at: the running
/// worklog stops at that time and the chosen task starts there (ADR 0057).
/// Needs no open bridge.
///
/// The request is JSON: `{"runningStart", "runningTaskName", "taskName",
/// "taskEnd", "now", "timeZone", "intervalMinutes", "typed"}`. `taskEnd` is
/// the end of the chosen task's latest completed worklog, or null when it has
/// none or the client doesn't know it. `intervalMinutes` is 5, 10, 15 or 30,
/// and `typed` is the text the user typed, or null. The answer holds
/// `suggestions`, each `{"at", "minutesAgo"}`, oldest first, `preselected`,
/// the index of the suggestion to highlight, and `typedAt`, the instant the
/// typed text names. `problem` and `message` explain why the typed text names
/// no usable time, or, without typed text, that there are no suggestions;
/// both are null otherwise. Send the chosen instant as the switch's operation
/// time with `tt_bridge_start_tracking_if_active_at`.
///
/// # Safety
/// `request` must be null or a valid C string. Free the result with
/// `tt_bridge_string_free`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tt_bridge_switch_times(request: *const c_char) -> *mut c_char {
    // SAFETY: The caller supplies a valid C string or null.
    unsafe { with_request(request, switch_times) }
}

#[cfg(test)]
mod tests {
    use std::ffi::CString;

    use serde_json::{Value, json};

    use super::*;
    use crate::test_support::response;

    fn call(request: &Value) -> Value {
        let text = CString::new(request.to_string()).unwrap();
        // SAFETY: The request is a live C string and the result is released by `response`.
        response(unsafe { tt_bridge_switch_times(text.as_ptr()) })
    }

    /// Code review started at 15:30 in Berlin; it is 16:42:30 there now.
    fn request(typed: Value) -> Value {
        json!({
            "runningStart": "2026-11-18T14:30:00Z",
            "runningTaskName": "Code review",
            "taskName": "Standup",
            "taskEnd": null,
            "now": "2026-11-18T15:42:30.5Z",
            "timeZone": "Europe/Berlin",
            "intervalMinutes": 15,
            "typed": typed,
        })
    }

    #[test]
    fn suggestions_come_with_their_minutes_ago_and_the_preselected_one() {
        assert_eq!(
            call(&request(Value::Null)),
            json!({ "data": {
                "suggestions": [
                    { "at": "2026-11-18T14:45:00.000000Z", "minutesAgo": 57 },
                    { "at": "2026-11-18T15:00:00.000000Z", "minutesAgo": 42 },
                    { "at": "2026-11-18T15:15:00.000000Z", "minutesAgo": 27 },
                    { "at": "2026-11-18T15:30:00.000000Z", "minutesAgo": 12 },
                ],
                "preselected": 3,
                "typedAt": null,
                "problem": null,
                "message": null,
            }})
        );
    }

    #[test]
    fn a_typed_time_comes_back_as_an_instant() {
        let data = &call(&request(json!("16:05")))["data"];
        assert_eq!(data["typedAt"], json!("2026-11-18T15:05:00.000000Z"));
        assert_eq!(data["problem"], Value::Null);
        assert_eq!(data["message"], Value::Null);
        assert_eq!(data["suggestions"].as_array().map(Vec::len), Some(4));
        assert_eq!(
            call(&request(json!("  ")))["data"],
            call(&request(Value::Null))["data"],
            "blank text is no typed time"
        );
    }

    #[test]
    fn every_problem_has_a_kind_and_a_message() {
        let mut fresh = request(Value::Null);
        fresh["runningStart"] = json!("2026-11-18T15:41:00Z");
        let mut just_tracked = request(Value::Null);
        just_tracked["taskEnd"] = json!("2026-11-18T15:41:00Z");
        let mut tracked_before = fresh.clone();
        // The running task followed the chosen one without a gap.
        tracked_before["taskEnd"] = tracked_before["runningStart"].clone();
        let mut overlapping = request(json!("16:19"));
        overlapping["taskEnd"] = json!("2026-11-18T15:20:00Z");
        for (body, kind, message) in [
            (
                request(json!("soon")),
                "unreadable",
                "Type a time like 9:45, or -15 for 15 minutes ago.",
            ),
            (
                request(json!("16:43")),
                "inFuture",
                "That time is still ahead.",
            ),
            (
                request(json!("15:30")),
                "notAfterStart",
                "Code review started at 15:30. Pick a later time.",
            ),
            (
                fresh,
                "noSuggestions",
                "Code review started less than 5 minutes ago.",
            ),
            (
                tracked_before,
                "noSuggestions",
                "Code review started less than 5 minutes ago.",
            ),
            (
                just_tracked,
                "noSuggestions",
                "Standup was tracked until 16:41, less than 5 minutes ago.",
            ),
            (
                overlapping,
                "overlapsTask",
                "Standup was tracked until 16:20. Pick a later time.",
            ),
        ] {
            let data = &call(&body)["data"];
            assert_eq!(data["problem"], json!(kind), "{body}");
            assert_eq!(data["message"], json!(message), "{body}");
            assert_eq!(data["typedAt"], Value::Null, "{body}");
        }
        let mut skipped = request(json!("2:30"));
        skipped["runningStart"] = json!("2026-03-28T20:00:00Z");
        skipped["now"] = json!("2026-03-29T05:00:00Z");
        assert_eq!(call(&skipped)["data"]["problem"], json!("skipped"));
        assert_eq!(
            call(&skipped)["data"]["message"],
            json!("This time doesn't exist today because the clocks change.")
        );
    }

    #[test]
    fn invalid_requests_name_the_bad_value() {
        let mut bad_start = request(Value::Null);
        bad_start["runningStart"] = json!("nine");
        let mut bad_end = request(Value::Null);
        bad_end["taskEnd"] = json!("ten");
        let mut bad_now = request(Value::Null);
        bad_now["now"] = json!("noon");
        let mut bad_zone = request(Value::Null);
        bad_zone["timeZone"] = json!("Mars/Base");
        let mut bad_interval = request(Value::Null);
        bad_interval["intervalMinutes"] = json!(20);
        for (body, message) in [
            (bad_start, "Invalid running start timestamp"),
            (bad_end, "Invalid task end timestamp"),
            (bad_now, "Invalid current time"),
            (bad_zone, "Invalid time zone"),
            (bad_interval, "The interval must be 5, 10, 15 or 30 minutes"),
        ] {
            assert_eq!(call(&body)["error"], json!(message), "{body}");
        }
    }
}
