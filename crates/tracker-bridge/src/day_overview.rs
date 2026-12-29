use std::ffi::c_char;

use jiff::Timestamp;
use jiff::tz::TimeZone;
use serde::Serialize;
use tracker_application::day_overview::{OverviewDay, OverviewSegment, TaskTotal, UntrackedGap};
use tracker_application::project_totals::ProjectTotal;
use tracker_application::{ApplicationError, ApplicationFailureSource};
use tracker_domain::Task;
use tracker_domain::calendar::format_date;

use crate::Bridge;
use crate::failure::BridgeError;
use crate::ffi::{read_text, timestamp, with_bridge};
use crate::worklog_days::{AxisJson, SegmentJson, segment_json};

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct OverviewJson {
    days: Vec<DayJson>,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct DayJson {
    date: String,
    total_seconds: i64,
    tracked_seconds: i64,
    untracked_seconds: i64,
    first_start: Option<String>,
    last_end: Option<String>,
    axis: AxisJson,
    segments: Vec<OverviewSegmentJson>,
    gaps: Vec<GapJson>,
    task_totals: Vec<TaskTotalJson>,
    project_totals: Vec<ProjectTotalJson>,
}

/// A segment in the `tt_bridge_worklog_days` format plus its task and its
/// whole worklog's start and end. Midnight cuts the segment but not those, so
/// a client can open the worklog dialogs with the values the write expects.
#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct OverviewSegmentJson {
    #[serde(flatten)]
    segment: SegmentJson,
    #[serde(flatten)]
    task: TaskRefJson,
    worklog_start: String,
    /// `None` while the worklog runs.
    worklog_end: Option<String>,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct GapJson {
    start: String,
    end: String,
    start_hour: f64,
    end_hour: f64,
    seconds: i64,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct TaskTotalJson {
    #[serde(flatten)]
    task: TaskRefJson,
    seconds: i64,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct ProjectTotalJson {
    /// `None` for the tasks without a project.
    project_id: Option<String>,
    seconds: i64,
}

/// The task fields that segments and totals carry, so clients need no
/// lookup for the task, also for an archived one.
#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct TaskRefJson {
    task_id: String,
    task_name: String,
    task_archived: bool,
    /// The client has the projects' names from the task list.
    project_id: Option<String>,
}

impl From<&Task> for TaskRefJson {
    fn from(task: &Task) -> Self {
        Self {
            task_id: task.id().to_string(),
            task_name: task.name().as_str().to_owned(),
            task_archived: task.is_archived(),
            project_id: task.project_id().map(|id| id.to_string()),
        }
    }
}

fn day_json(day: &OverviewDay) -> DayJson {
    DayJson {
        date: format_date(day.date),
        total_seconds: day.total_seconds,
        tracked_seconds: day.tracked_seconds,
        untracked_seconds: day.untracked_seconds,
        first_start: day.first_start.map(timestamp),
        last_end: day.last_end.map(timestamp),
        axis: day.axis.into(),
        segments: day.segments.iter().map(overview_segment_json).collect(),
        gaps: day.gaps.iter().map(gap_json).collect(),
        task_totals: day.task_totals.iter().map(task_total_json).collect(),
        project_totals: day.project_totals.iter().map(project_total_json).collect(),
    }
}

fn overview_segment_json(
    OverviewSegment {
        task,
        segment,
        worklog_times,
    }: &OverviewSegment,
) -> OverviewSegmentJson {
    OverviewSegmentJson {
        segment: segment_json(segment),
        task: task.into(),
        worklog_start: timestamp(worklog_times.start()),
        worklog_end: worklog_times.end().map(timestamp),
    }
}

fn gap_json(gap: &UntrackedGap) -> GapJson {
    GapJson {
        start: timestamp(gap.start),
        end: timestamp(gap.end),
        start_hour: gap.start_hour,
        end_hour: gap.end_hour,
        seconds: gap.seconds,
    }
}

fn task_total_json(total: &TaskTotal) -> TaskTotalJson {
    TaskTotalJson {
        task: (&total.task).into(),
        seconds: total.seconds,
    }
}

fn project_total_json(total: &ProjectTotal) -> ProjectTotalJson {
    ProjectTotalJson {
        project_id: total.project.map(|id| id.to_string()),
        seconds: total.duration.as_secs(),
    }
}

/// Maps a failed read.
fn read_error(error: ApplicationError) -> BridgeError {
    let kind = match error.failure().source() {
        ApplicationFailureSource::RemoteUnavailable => "unavailable",
        ApplicationFailureSource::RemoteProtocol => "protocol",
        _ => "general",
    };
    BridgeError::new(&error, kind, false)
}

fn overview(
    bridge: &mut Bridge,
    timezone: &TimeZone,
    now: Timestamp,
) -> Result<OverviewJson, BridgeError> {
    let days = bridge
        .application
        .day_overview(timezone, now)
        .map_err(read_error)?;
    Ok(OverviewJson {
        days: days.iter().map(day_json).collect(),
    })
}

/// Returns the day overview: the last seven local days of `time_zone` (an
/// IANA name), oldest first with today last, across all tasks. `now` ends
/// the running worklog and picks today.
///
/// Each day carries its date, totals, segments, gaps, totals per task and per
/// project, and hour axis. Segments and task totals name their task, archived
/// tasks included. Segments also carry their whole worklog's start and end,
/// which midnight doesn't cut.
///
/// # Safety
/// `bridge` must be live and uniquely accessed. Strings must be null or valid
/// C strings. Free the result with `tt_bridge_string_free`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tt_bridge_day_overview(
    bridge: *mut Bridge,
    time_zone: *const c_char,
    now: *const c_char,
) -> *mut c_char {
    // SAFETY: The caller supplies exclusive access to a live bridge or null,
    // and valid C strings or null.
    unsafe {
        with_bridge(bridge, |bridge| {
            let timezone: TimeZone = read_text(time_zone, "Invalid time zone")?;
            let now: Timestamp = read_text(now, "Invalid current time")?;
            overview(bridge, &timezone, now)
        })
    }
}
