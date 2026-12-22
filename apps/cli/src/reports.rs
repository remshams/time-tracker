use jiff::Timestamp;
use jiff::civil::Date;
use jiff::tz::TimeZone;
use serde_json::{Value, json};
use tracker_application::calendar_reports::{self, CalendarPreset, CalendarRangeError};
use tracker_application::timestamps::canonical_timestamp;
use tracker_protocol::TaskDto;
use tracker_protocol::timestamp::format;

use crate::CliError;
use crate::args::{Preset, ReportArgs};
use crate::backend::Backend;
use crate::timezone::default_timezone;

pub(crate) struct Range {
    pub start: Timestamp,
    pub end: Timestamp,
    pub timezone: TimeZone,
}

/// Emits report bounds and cutoff at the same microsecond precision used for totals.
pub(crate) async fn execute(
    backend: &mut Backend,
    range: Range,
    now: Timestamp,
) -> Result<Value, CliError> {
    let now = canonical_timestamp(now);
    let totals = backend.report_totals(range.start, range.end, now).await?;
    let rows: Vec<_> = totals
        .rows
        .iter()
        .map(|row| json!({
            "task": TaskDto::from(&row.task),
            "duration_us": i64::try_from(row.duration.as_micros()).expect("application validated report duration"),
        }))
        .collect();
    Ok(json!({
        "start": format(range.start), "end": format(range.end),
        "timezone": range.timezone.iana_name().unwrap_or_default(), "as_of": format(now),
        "rows": rows, "total_us": i64::try_from(totals.total.as_micros()).expect("application validated report duration"),
    }))
}

/// Resolves calendar or UTC inputs into a positive half-open microsecond interval.
pub(crate) fn range(args: &ReportArgs, now: Timestamp) -> Result<Range, CliError> {
    let timezone = args.timezone.clone().unwrap_or_else(default_timezone);
    let (start, end) = if let (Some(start), Some(end)) = (args.start, args.end) {
        (start, end)
    } else {
        let (from, to) = if let (Some(from), Some(to)) = (args.from, args.to) {
            (from, to)
        } else {
            preset_dates(
                args.preset.unwrap_or(Preset::Today),
                timezone.to_datetime(now).date(),
            )
            .ok_or_else(|| CliError::input("report dates exceed the supported range"))?
        };
        calendar_reports::inclusive_range(&timezone, from, to).map_err(calendar_error)?
    };
    let (start, end) = (canonical_timestamp(start), canonical_timestamp(end));
    if end <= start {
        return Err(CliError::input("report end must be later than start"));
    }
    Ok(Range {
        start,
        end,
        timezone,
    })
}

pub(crate) fn preset_dates(preset: Preset, today: Date) -> Option<(Date, Date)> {
    let preset = match preset {
        Preset::Today => CalendarPreset::Today,
        Preset::Yesterday => CalendarPreset::Yesterday,
        Preset::Week => CalendarPreset::Week,
        Preset::Month => CalendarPreset::Month,
        Preset::Year => CalendarPreset::Year,
    };
    calendar_reports::preset_dates(preset, today)
}

fn calendar_error(error: CalendarRangeError) -> CliError {
    CliError::input(match error {
        CalendarRangeError::ReversedDates => "--from must be on or before --to",
        CalendarRangeError::DatesOutOfRange => "report dates exceed the supported range",
        CalendarRangeError::MissingDay => "calendar day does not exist in this timezone",
        CalendarRangeError::BoundaryOutOfRange => "date exceeds the supported range",
    })
}
