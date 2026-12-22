use std::ffi::c_char;

use chrono::{DateTime, Utc};
use chrono_tz::Tz;
use serde::{Deserialize, Serialize};
use tracker_application::worklog_days::{
    HourAxis, WorklogDay, WorklogDays, WorklogSegment, group_worklog_days,
};
use tracker_domain::{WorklogId, WorklogTimes};

use crate::backend::BridgeError;
use crate::ffi::{parse, timestamp, with_request};

#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct DaysRequest {
    worklogs: Vec<WorklogRequest>,
    time_zone: String,
    now: String,
    #[serde(default)]
    has_older: bool,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct WorklogRequest {
    id: String,
    start: String,
    end: Option<String>,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct DaysJson {
    days: Vec<DayJson>,
    axis: AxisJson,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct DayJson {
    date: String,
    days_ago: i64,
    total_seconds: Option<i64>,
    segments: Vec<SegmentJson>,
}

/// One segment as both `tt_bridge_worklog_days` and the day overview send it.
#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub(crate) struct SegmentJson {
    worklog_id: String,
    key: String,
    start: String,
    end: String,
    start_hour: f64,
    end_hour: f64,
    seconds: i64,
    offset_seconds: i64,
    continues_before: bool,
    continues_after: bool,
    running: bool,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub(crate) struct AxisJson {
    start_hour: u32,
    end_hour: u32,
}

impl From<HourAxis> for AxisJson {
    fn from(
        HourAxis {
            start_hour,
            end_hour,
        }: HourAxis,
    ) -> Self {
        Self {
            start_hour,
            end_hour,
        }
    }
}

fn worklog(request: &WorklogRequest) -> Result<(WorklogId, WorklogTimes), BridgeError> {
    let id = parse(&request.id, "Invalid worklog ID")?;
    let start = parse(&request.start, "Invalid worklog start timestamp")?;
    let end = request
        .end
        .as_deref()
        .map(|end| parse(end, "Invalid worklog end timestamp"))
        .transpose()?;
    Ok((id, WorklogTimes::new(start, end)))
}

fn days(request: DaysRequest) -> Result<DaysJson, BridgeError> {
    let worklogs = request
        .worklogs
        .iter()
        .map(worklog)
        .collect::<Result<Vec<_>, _>>()?;
    let timezone: Tz = parse(&request.time_zone, "Invalid time zone")?;
    let now: DateTime<Utc> = parse(&request.now, "Invalid current time")?;
    group_worklog_days(&worklogs, timezone, now, request.has_older)
        .map(days_json)
        .map_err(|error| error.to_string().into())
}

fn days_json(days: WorklogDays) -> DaysJson {
    DaysJson {
        days: days.days.into_iter().map(day_json).collect(),
        axis: days.axis.into(),
    }
}

fn day_json(day: WorklogDay) -> DayJson {
    DayJson {
        date: day.date.to_string(),
        days_ago: day.days_ago,
        total_seconds: day.total_seconds,
        segments: day.segments.iter().map(segment_json).collect(),
    }
}

pub(crate) fn segment_json(segment: &WorklogSegment) -> SegmentJson {
    SegmentJson {
        worklog_id: segment.worklog_id.to_string(),
        key: segment.key(),
        start: timestamp(segment.start),
        end: timestamp(segment.end),
        start_hour: segment.start_hour,
        end_hour: segment.end_hour,
        seconds: segment.seconds,
        offset_seconds: segment.offset_seconds,
        continues_before: segment.continues_before,
        continues_after: segment.continues_after,
        running: segment.running,
    }
}

/// Groups worklogs into local days of an IANA time zone, newest day first,
/// with one hour axis for all days. Needs no open bridge.
///
/// The request is JSON:
/// `{"worklogs": [{"id", "start", "end"}], "timeZone", "now", "hasOlder"}`.
/// A null `end` is the running worklog, which ends at `now`.
///
/// # Safety
/// `request` must be null or a valid C string. Free the result with
/// `tt_bridge_string_free`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tt_bridge_worklog_days(request: *const c_char) -> *mut c_char {
    // SAFETY: The caller supplies a valid C string or null.
    unsafe { with_request(request, days) }
}

#[cfg(test)]
mod tests {
    use std::ffi::CString;

    use serde_json::{Value, json};

    use super::*;
    use crate::test_support::response;

    const ID: &str = "00000000-0000-7000-8000-000000000001";

    fn call(request: &Value) -> Value {
        let text = CString::new(request.to_string()).unwrap();
        // SAFETY: The request is a live C string and the result is released by `response`.
        response(unsafe { tt_bridge_worklog_days(text.as_ptr()) })
    }

    fn request(worklogs: Value) -> Value {
        json!({
            "worklogs": worklogs,
            "timeZone": "Europe/Berlin",
            "now": "2026-11-10T12:00:00Z",
        })
    }

    #[test]
    fn a_running_worklog_over_midnight_returns_both_days_and_the_axis() {
        let result = call(&request(
            json!([{ "id": ID, "start": "2026-11-09T22:00:00Z", "end": null }]),
        ));
        assert_eq!(
            result,
            json!({ "data": {
                "days": [
                    {
                        "date": "2026-11-10",
                        "daysAgo": 0,
                        "totalSeconds": 46800,
                        "segments": [{
                            "worklogId": ID,
                            "key": format!("{ID}@2026-11-10"),
                            "start": "2026-11-09T23:00:00.000000Z",
                            "end": "2026-11-10T12:00:00.000000Z",
                            "startHour": 0.0,
                            "endHour": 13.0,
                            "seconds": 46800,
                            "offsetSeconds": 3600,
                            "continuesBefore": true,
                            "continuesAfter": false,
                            "running": true,
                        }],
                    },
                    {
                        "date": "2026-11-09",
                        "daysAgo": 1,
                        "totalSeconds": 3600,
                        "segments": [{
                            "worklogId": ID,
                            "key": format!("{ID}@2026-11-09"),
                            "start": "2026-11-09T22:00:00.000000Z",
                            "end": "2026-11-09T23:00:00.000000Z",
                            "startHour": 23.0,
                            "endHour": 24.0,
                            "seconds": 3600,
                            "offsetSeconds": 0,
                            "continuesBefore": false,
                            "continuesAfter": true,
                            "running": false,
                        }],
                    },
                ],
                "axis": { "startHour": 0, "endHour": 24 },
            }})
        );
    }

    /// The apps send timestamps with milliseconds or with nanoseconds; the
    /// bridge answers with six fraction digits and four-digit years, with a
    /// sign before year 0.
    #[test]
    fn timestamps_and_dates_keep_their_text() {
        let mut body = request(json!([{
            "id": ID,
            "start": "2026-11-10T08:00:00.123Z",
            "end": "2026-11-10T09:00:00.000123456+00:00",
        }]));
        body["timeZone"] = json!("UTC");
        let segment = &call(&body)["data"]["days"][0]["segments"][0];
        assert_eq!(segment["start"], json!("2026-11-10T08:00:00.123000Z"));
        assert_eq!(segment["end"], json!("2026-11-10T09:00:00.000123Z"));

        let mut body = request(json!([{
            "id": ID, "start": "-0001-06-01T08:00:00Z", "end": "-0001-06-01T09:00:00Z"
        }]));
        body["timeZone"] = json!("UTC");
        let day = &call(&body)["data"]["days"][0];
        assert_eq!(day["date"], json!("-0001-06-01"));
        assert_eq!(
            day["segments"][0]["key"],
            json!(format!("{ID}@-0001-06-01"))
        );
        assert_eq!(
            day["segments"][0]["start"],
            json!("-0001-06-01T08:00:00.000000Z")
        );
    }

    /// IANA names match exactly, so a name in other letter case is unknown.
    #[test]
    fn time_zone_names_match_their_letter_case() {
        let mut body = request(json!([]));
        body["timeZone"] = json!("europe/berlin");
        assert_eq!(call(&body)["error"], json!("Invalid time zone"));
    }

    #[test]
    fn has_older_hides_the_oldest_total() {
        let mut body = request(json!([{
            "id": ID, "start": "2026-11-10T08:00:00Z", "end": "2026-11-10T09:00:00Z"
        }]));
        assert_eq!(call(&body)["data"]["days"][0]["totalSeconds"], json!(3600));
        body["hasOlder"] = json!(true);
        assert_eq!(call(&body)["data"]["days"][0]["totalSeconds"], Value::Null);
    }

    #[test]
    fn no_worklogs_return_no_days() {
        assert_eq!(
            call(&request(json!([]))),
            json!({ "data": { "days": [], "axis": { "startHour": 9, "endHour": 17 } } })
        );
    }

    #[test]
    fn invalid_requests_name_the_bad_value() {
        let worklog =
            |id: &str, start: &str, end: Value| json!([{ "id": id, "start": start, "end": end }]);
        let mut bad_zone = request(json!([]));
        bad_zone["timeZone"] = json!("Mars/Base");
        let mut bad_now = request(json!([]));
        bad_now["now"] = json!("noon");
        let mut beyond_last_date = request(json!([]));
        beyond_last_date["timeZone"] = json!("Asia/Tokyo");
        beyond_last_date["now"] = json!("+262142-12-31T23:59:59Z");
        let mut unknown = request(json!([]));
        unknown["extra"] = json!(1);
        for (body, message) in [
            (
                request(worklog("w1", "2026-11-10T08:00:00Z", Value::Null)),
                "Invalid worklog ID",
            ),
            (
                request(worklog(ID, "today", Value::Null)),
                "Invalid worklog start timestamp",
            ),
            (
                request(worklog(ID, "2026-11-10T08:00:00Z", json!("later"))),
                "Invalid worklog end timestamp",
            ),
            (bad_zone, "Invalid time zone"),
            (bad_now, "Invalid current time"),
            (
                beyond_last_date,
                "A timestamp has no local date in this time zone",
            ),
        ] {
            assert_eq!(call(&body)["error"], json!(message), "{body}");
        }
        let error = call(&unknown)["error"].as_str().unwrap().to_owned();
        assert!(
            error.starts_with("Invalid request: unknown field `extra`"),
            "{error}"
        );
        // SAFETY: A null request is allowed and fails without reading memory.
        let null = response(unsafe { tt_bridge_worklog_days(std::ptr::null()) });
        assert_eq!(null["error"], json!("Invalid request"));
    }
}
