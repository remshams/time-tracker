use jiff::civil::Date;
use jiff::tz::TimeZone;
use jiff::{SignedDuration, Timestamp};
use serde_json::{Value, json};
use tracker_application::calendar_reports::{self, CalendarPreset, CalendarRangeError};
use tracker_application::project_totals::project_totals;
use tracker_application::timestamps::canonical_timestamp;
use tracker_protocol::TaskDto;
use tracker_protocol::timestamp::format;
use tracker_remote::RemoteError;

use crate::args::{Preset, ReportArgs};
use crate::backend::Backend;
use crate::timezone::default_timezone;
use crate::{CliError, projects};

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
    let report = backend
        .refresh_task_list_with_totals(range.start, range.end, now)
        .await?;
    // The same read returned the tasks and projects, so the names fit the totals.
    let projects = backend.projects();
    let mut rows = Vec::with_capacity(report.rows.len());
    let mut project_times = Vec::with_capacity(report.rows.len());
    for row in &report.rows {
        let task = backend.task(row.task_id).ok_or_else(|| {
            CliError::remote(RemoteError::Protocol("report task is not listed".into()))
        })?;
        rows.push(json!({
            "task": TaskDto::from(task),
            "duration_us": micros(row.duration),
            "project_name": projects::name(projects, task.project_id()),
        }));
        project_times.push((task.project_id(), row.duration));
    }
    let project_totals: Vec<_> = project_totals(project_times)
        .iter()
        .map(|total| {
            json!({
                "project_id": total.project.map(|id| id.to_string()),
                "project_name": projects::name(projects, total.project),
                "duration_us": micros(total.duration),
            })
        })
        .collect();
    Ok(json!({
        "start": format(range.start), "end": format(range.end),
        "timezone": range.timezone.iana_name().unwrap_or_default(), "as_of": format(now),
        "rows": rows, "total_us": micros(report.total), "project_totals": project_totals,
    }))
}

fn micros(duration: SignedDuration) -> i64 {
    i64::try_from(duration.as_micros()).expect("application validated report duration")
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
