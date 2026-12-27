use std::ffi::c_char;

use jiff::Timestamp;
use jiff::tz::TimeZone;
use serde::{Deserialize, Serialize};
use tracker_application::worklog_correction::{
    CorrectionInstant, CorrectionPreview, CorrectionProblem, LocalTimeError,
    preview_worklog_correction,
};
use tracker_domain::{WorklogCorrectionError, WorklogTimes};

use crate::failure::BridgeError;
use crate::ffi::{parse, timestamp, with_request};

#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct PreviewRequest {
    original_start: String,
    original_end: Option<String>,
    start: Option<InstantRequest>,
    end: Option<InstantRequest>,
    time_zone: String,
    now: String,
}

/// Either local `date` and `time` fields or a resolved instant `at`.
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct InstantRequest {
    date: Option<String>,
    time: Option<String>,
    at: Option<String>,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct PreviewJson {
    start: Option<String>,
    end: Option<String>,
    duration_seconds: Option<i64>,
    problem: Option<&'static str>,
    message: Option<&'static str>,
}

impl InstantRequest {
    fn instant(&self, side: &str) -> Result<CorrectionInstant<'_>, BridgeError> {
        match (&self.date, &self.time, &self.at) {
            (Some(date), Some(time), None) => Ok(CorrectionInstant::Local { date, time }),
            (None, None, Some(at)) => Ok(CorrectionInstant::At(parse(
                at,
                &format!("Invalid {side} timestamp"),
            )?)),
            _ => Err(format!("The {side} needs a date and a time, or an instant").into()),
        }
    }
}

fn preview(request: PreviewRequest) -> Result<PreviewJson, BridgeError> {
    let original_start = parse(&request.original_start, "Invalid original start timestamp")?;
    let original_end = request
        .original_end
        .as_deref()
        .map(|end| parse(end, "Invalid original end timestamp"))
        .transpose()?;
    let start = request
        .start
        .as_ref()
        .map(|value| value.instant("start"))
        .transpose()?;
    let end = request
        .end
        .as_ref()
        .map(|value| value.instant("end"))
        .transpose()?;
    let timezone: TimeZone = parse(&request.time_zone, "Invalid time zone")?;
    let now: Timestamp = parse(&request.now, "Invalid current time")?;
    Ok(preview_json(preview_worklog_correction(
        WorklogTimes::new(original_start, original_end),
        start,
        end,
        &timezone,
        now,
    )))
}

fn preview_json(preview: CorrectionPreview) -> PreviewJson {
    let problem = preview.problem.map(problem_text);
    PreviewJson {
        start: preview.start.map(timestamp),
        end: preview.end.map(timestamp),
        duration_seconds: preview.duration_seconds,
        problem: problem.map(|(kind, _)| kind),
        message: problem.map(|(_, message)| message),
    }
}

/// The stable kind a client can match on, and an English message to show.
fn problem_text(problem: CorrectionProblem) -> (&'static str, &'static str) {
    const UNREADABLE: &str =
        "Enter the date as YYYY-MM-DD and the time as HH:MM, for example 2026-11-20 and 09:30.";
    const SKIPPED: &str = "This time doesn't exist on this day because the clocks change.";
    const ORDER: &str = "End must be after Start.";
    match problem {
        CorrectionProblem::Start(LocalTimeError::Unreadable) => ("unreadableStart", UNREADABLE),
        CorrectionProblem::Start(LocalTimeError::Skipped) => ("skippedStart", SKIPPED),
        CorrectionProblem::End(LocalTimeError::Unreadable) => ("unreadableEnd", UNREADABLE),
        CorrectionProblem::End(LocalTimeError::Skipped) => ("skippedEnd", SKIPPED),
        CorrectionProblem::Rule(rule) => match rule {
            WorklogCorrectionError::ZeroDuration => ("zeroDuration", ORDER),
            WorklogCorrectionError::EndBeforeStart => ("endBeforeStart", ORDER),
            WorklogCorrectionError::StartAfterOccurredAt => {
                ("startInFuture", "Start must not be in the future.")
            }
            WorklogCorrectionError::EndAfterOccurredAt => {
                ("endInFuture", "End must not be in the future.")
            }
            WorklogCorrectionError::TooEarly(_) => (
                "tooEarly",
                "Start and End must not be before 1970. Enter the year with four digits.",
            ),
            WorklogCorrectionError::CompletionStateChanged => (
                "completionStateChanged",
                "A correction can't stop or restart a running worklog.",
            ),
        },
    }
}

/// Checks a worklog correction while the user edits it, with the rules the
/// correction write applies. Needs no open bridge.
///
/// The request is JSON: `{"originalStart", "originalEnd", "start", "end",
/// "timeZone", "now"}`. `start` and `end` are null to keep the original
/// value, `{"date": "YYYY-MM-DD", "time": "HH:MM"}` in the IANA time zone, or
/// `{"at": timestamp}`. The answer holds the canonical `start` and `end` to
/// send to `tt_bridge_correct_worklog_at`, `durationSeconds`, and `problem`
/// and `message`, which are null when the times pass the write's time rules
/// at `now`. The write can still reject a worklog that changed meanwhile or an
/// overlap.
///
/// # Safety
/// `request` must be null or a valid C string. Free the result with
/// `tt_bridge_string_free`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tt_bridge_preview_worklog_correction(
    request: *const c_char,
) -> *mut c_char {
    // SAFETY: The caller supplies a valid C string or null.
    unsafe { with_request(request, preview) }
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
        response(unsafe { tt_bridge_preview_worklog_correction(text.as_ptr()) })
    }

    fn request(start: Value, end: Value) -> Value {
        json!({
            "originalStart": "2026-11-18T09:00:12.345678Z",
            "originalEnd": "2026-11-18T10:00:00Z",
            "start": start,
            "end": end,
            "timeZone": "Europe/Berlin",
            "now": "2026-11-18T12:00:00Z",
        })
    }

    fn local(date: &str, time: &str) -> Value {
        json!({ "date": date, "time": time })
    }

    #[test]
    fn accepted_times_come_back_canonical_with_their_duration() {
        assert_eq!(
            call(&request(
                local("2026-11-18", "9:30"),
                json!({ "at": "2026-11-18T09:45:00.1234567Z" })
            )),
            json!({ "data": {
                "start": "2026-11-18T08:30:00.000000Z",
                "end": "2026-11-18T09:45:00.123456Z",
                "durationSeconds": 4500,
                "problem": null,
                "message": null,
            }})
        );
        assert_eq!(
            call(&request(Value::Null, Value::Null))["data"]["start"],
            json!("2026-11-18T09:00:12.345678Z"),
            "an unchanged field keeps the original seconds and fraction"
        );
    }

    #[test]
    fn every_problem_has_a_kind_and_a_message() {
        let unreadable =
            "Enter the date as YYYY-MM-DD and the time as HH:MM, for example 2026-11-20 and 09:30.";
        let skipped = "This time doesn't exist on this day because the clocks change.";
        let mut running = request(Value::Null, local("2026-11-18", "11:00"));
        running["originalEnd"] = Value::Null;
        for (body, kind, message) in [
            (
                request(local("2026-11-18", "9.30"), Value::Null),
                "unreadableStart",
                unreadable,
            ),
            (
                request(Value::Null, local("18.11.2026", "10:00")),
                "unreadableEnd",
                unreadable,
            ),
            (
                request(local("2026-03-29", "02:30"), Value::Null),
                "skippedStart",
                skipped,
            ),
            (
                request(Value::Null, local("2026-03-29", "02:30")),
                "skippedEnd",
                skipped,
            ),
            (
                request(local("2026-11-18", "11:00"), local("2026-11-18", "11:00")),
                "zeroDuration",
                "End must be after Start.",
            ),
            (
                request(local("2026-11-18", "11:00"), local("2026-11-18", "10:00")),
                "endBeforeStart",
                "End must be after Start.",
            ),
            (
                request(local("2026-11-18", "13:01"), local("2026-11-18", "13:30")),
                "startInFuture",
                "Start must not be in the future.",
            ),
            (
                request(Value::Null, local("2026-11-18", "13:01")),
                "endInFuture",
                "End must not be in the future.",
            ),
            (
                request(Value::Null, json!({ "at": "0026-11-18T09:45:00Z" })),
                "tooEarly",
                "Start and End must not be before 1970. Enter the year with four digits.",
            ),
            (
                running,
                "completionStateChanged",
                "A correction can't stop or restart a running worklog.",
            ),
        ] {
            let data = &call(&body)["data"];
            assert_eq!(data["problem"], json!(kind), "{body}");
            assert_eq!(data["message"], json!(message), "{body}");
        }
    }

    #[test]
    fn invalid_requests_name_the_bad_value() {
        let mut bad_original = request(Value::Null, Value::Null);
        bad_original["originalStart"] = json!("nine");
        let mut bad_original_end = request(Value::Null, Value::Null);
        bad_original_end["originalEnd"] = json!("ten");
        let mut bad_zone = request(Value::Null, Value::Null);
        bad_zone["timeZone"] = json!("Mars/Base");
        let mut bad_now = request(Value::Null, Value::Null);
        bad_now["now"] = json!("noon");
        for (body, message) in [
            (bad_original, "Invalid original start timestamp"),
            (bad_original_end, "Invalid original end timestamp"),
            (bad_zone, "Invalid time zone"),
            (bad_now, "Invalid current time"),
            (
                request(json!({ "at": "soon" }), Value::Null),
                "Invalid start timestamp",
            ),
            (
                request(Value::Null, json!({ "at": "soon" })),
                "Invalid end timestamp",
            ),
            (
                request(json!({ "date": "2026-11-18" }), Value::Null),
                "The start needs a date and a time, or an instant",
            ),
            (
                request(
                    Value::Null,
                    json!({ "date": "2026-11-18", "time": "10:00", "at": "2026-11-18T09:00:00Z" }),
                ),
                "The end needs a date and a time, or an instant",
            ),
        ] {
            assert_eq!(call(&body)["error"], json!(message), "{body}");
        }
    }
}
