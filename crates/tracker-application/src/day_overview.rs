//! The day overview: the last seven local days of worklogs across all tasks.
//!
//! The core splits the worklogs at midnight on the week's dates, as
//! [`group_worklog_days`](crate::worklog_days::group_worklog_days) does, and
//! adds what the overview shows around the timeline: the gaps, the totals per
//! task and project, the hour axis and the day facts. Clients draw the days as
//! they come and don't split, sum or measure worklogs themselves (ADR 0052).

use std::collections::HashMap;

use jiff::civil::Date;
use jiff::tz::TimeZone;
use jiff::{SignedDuration, Span, Timestamp};
use tracker_domain::{Task, WorklogId, WorklogTimes};

use crate::TaskWorklog;
use crate::project_totals::{ProjectTotal, project_totals};
use crate::worklog_days::{
    HourAxis, LocalDateOutOfRange, WorklogSegment, local_date, next_day_start, segments_on_dates,
    wall_clock_hours,
};

/// How many local days the overview shows, today included.
const OVERVIEW_DAYS: i64 = 7;

/// Untracked time shorter than this doesn't show as a gap.
const SHORTEST_GAP_SECONDS: i64 = 60;

/// The hours the axis always covers, so a short day still reads as a working day.
const WORKING_HOURS: HourAxis = HourAxis {
    start_hour: 8,
    end_hour: 18,
};

/// One local day of the overview.
#[derive(Debug, Clone, PartialEq)]
pub struct OverviewDay {
    pub date: Date,
    /// The sum of the segments' seconds. Worklogs of different tasks that
    /// overlap each count, so this equals the sum of the task totals.
    pub total_seconds: i64,
    /// Oldest start first; segments that start together keep the read order.
    pub segments: Vec<OverviewSegment>,
    /// Untracked stretches of at least a minute between the first start and
    /// the last end, oldest first.
    pub gaps: Vec<UntrackedGap>,
    /// Longest first, then by task name and ID.
    pub task_totals: Vec<TaskTotal>,
    /// One for each project in `task_totals`, longest first, and last the
    /// time without a project. Each is the sum of its tasks' totals.
    pub project_totals: Vec<ProjectTotal>,
    /// Each day has its own axis: the hours with segments, rounded out to
    /// whole hours, and at least 08:00 to 18:00.
    pub axis: HourAxis,
    /// The earliest segment start, or `None` without segments.
    pub first_start: Option<Timestamp>,
    /// The latest segment end, which is now while tracking runs on this day.
    pub last_end: Option<Timestamp>,
    /// Whole seconds in which at least one worklog ran: the total without
    /// the time that overlapping worklogs count twice. The covered time is
    /// rounded down once, not per worklog.
    pub tracked_seconds: i64,
    /// Whole seconds between the first start and the last end in which no
    /// worklog ran, short stretches included. With `tracked_seconds` it adds
    /// up to the whole seconds from the first start to the last end.
    pub untracked_seconds: i64,
}

/// A worklog's part on one day, the task it belongs to and the whole
/// worklog's times.
#[derive(Debug, Clone, PartialEq)]
pub struct OverviewSegment {
    pub task: Task,
    pub segment: WorklogSegment,
    /// The whole worklog's start and end, which midnight doesn't cut: the
    /// reviewed values that correction, split, move and deletion expect.
    pub worklog_times: WorklogTimes,
}

/// Untracked time between two worklogs.
#[derive(Debug, Clone, PartialEq)]
pub struct UntrackedGap {
    pub start: Timestamp,
    pub end: Timestamp,
    /// Wall-clock hours on the day, like a segment's.
    pub start_hour: f64,
    pub end_hour: f64,
    pub seconds: i64,
}

/// One task's time on one day.
#[derive(Debug, Clone, PartialEq)]
pub struct TaskTotal {
    pub task: Task,
    pub seconds: i64,
}

/// The instants the overview reads: from the start of the oldest day to the
/// start of tomorrow. A date that the time zone skipped moves the start to
/// the next date.
pub fn day_overview_range(
    timezone: &TimeZone,
    now: Timestamp,
) -> Result<(Timestamp, Timestamp), LocalDateOutOfRange> {
    let today = local_date(now, timezone);
    let before_oldest = days_before(today, OVERVIEW_DAYS)?;
    let from = next_day_start(timezone, before_oldest).ok_or(LocalDateOutOfRange)?;
    let to = next_day_start(timezone, today).ok_or(LocalDateOutOfRange)?;
    Ok((from, to))
}

/// Builds the overview's days from the worklogs that
/// [`day_overview_range`] selects, oldest first, with today last.
///
/// A running worklog ends at `now`. A worklog that crosses midnight has a
/// segment on each day, and each day counts only its own part. Days outside
/// the overview get no segments, however long ago a worklog started.
pub fn day_overview(
    worklogs: &[TaskWorklog],
    timezone: &TimeZone,
    now: Timestamp,
) -> Result<Vec<OverviewDay>, LocalDateOutOfRange> {
    let today = local_date(now, timezone);
    let oldest = days_before(today, OVERVIEW_DAYS - 1)?;
    let times: Vec<(WorklogId, WorklogTimes)> = worklogs
        .iter()
        .map(|row| (row.worklog.id(), row.worklog.times()))
        .collect();
    let rows: HashMap<WorklogId, &TaskWorklog> =
        worklogs.iter().map(|row| (row.worklog.id(), row)).collect();
    let mut segments_by_date: HashMap<Date, Vec<WorklogSegment>> = HashMap::new();
    for segment in segments_on_dates(&times, timezone, now, oldest..=today) {
        segments_by_date
            .entry(segment.date)
            .or_default()
            .push(segment);
    }
    (0..OVERVIEW_DAYS)
        .rev()
        .map(|days_ago| {
            let date = days_before(today, days_ago)?;
            let segments = segments_by_date.remove(&date).unwrap_or_default();
            Ok(overview_day(date, segments, &rows, timezone))
        })
        .collect()
}

/// The date `days` days before `date`.
fn days_before(date: Date, days: i64) -> Result<Date, LocalDateOutOfRange> {
    date.checked_sub(Span::new().days(days))
        .map_err(|_| LocalDateOutOfRange)
}

fn overview_day(
    date: Date,
    mut segments: Vec<WorklogSegment>,
    rows: &HashMap<WorklogId, &TaskWorklog>,
    timezone: &TimeZone,
) -> OverviewDay {
    // A stable sort, so segments that start together keep the read order.
    segments.sort_by_key(|segment| segment.start);
    let segments: Vec<OverviewSegment> = segments
        .into_iter()
        .map(|segment| {
            let row = rows[&segment.worklog_id];
            OverviewSegment {
                task: row.task.clone(),
                worklog_times: row.worklog.times(),
                segment,
            }
        })
        .collect();
    let total_seconds = segments.iter().map(|part| part.segment.seconds).sum();
    let task_totals = task_totals(&segments);
    let project_totals = project_totals(task_totals.iter().map(|total| {
        (
            total.task.project_id(),
            SignedDuration::from_secs(total.seconds),
        )
    }));
    let coverage = Coverage::of(&segments, date, timezone);
    OverviewDay {
        date,
        total_seconds,
        gaps: coverage.gaps,
        task_totals,
        project_totals,
        axis: overview_axis(&segments),
        first_start: segments.first().map(|part| part.segment.start),
        last_end: segments.iter().map(|part| part.segment.end).max(),
        tracked_seconds: coverage.tracked_seconds,
        untracked_seconds: coverage.untracked_seconds,
        segments,
    }
}

/// How the segments of one day cover its time.
struct Coverage {
    gaps: Vec<UntrackedGap>,
    tracked_seconds: i64,
    untracked_seconds: i64,
}

impl Coverage {
    /// Merges the segments, in start order, into the stretches that at least
    /// one of them covers. The covered time is measured at full precision and
    /// rounded down to whole seconds once; the untracked seconds are the rest
    /// of the whole seconds from the first start to the last end.
    fn of(segments: &[OverviewSegment], date: Date, timezone: &TimeZone) -> Self {
        let mut gaps = Vec::new();
        let mut covered = SignedDuration::ZERO;
        let mut stretch: Option<(Timestamp, Timestamp)> = None;
        for OverviewSegment { segment, .. } in segments {
            stretch = Some(match stretch {
                Some((from, until)) if segment.start <= until => (from, until.max(segment.end)),
                Some((from, until)) => {
                    covered += until.duration_since(from);
                    gaps.extend(untracked_gap(until, segment.start, date, timezone));
                    (segment.start, segment.end)
                }
                None => (segment.start, segment.end),
            });
        }
        let Some((from, until)) = stretch else {
            return Self {
                gaps,
                tracked_seconds: 0,
                untracked_seconds: 0,
            };
        };
        covered += until.duration_since(from);
        let tracked_seconds = covered.as_secs();
        let first_start = segments[0].segment.start;
        Self {
            gaps,
            tracked_seconds,
            untracked_seconds: until.duration_since(first_start).as_secs() - tracked_seconds,
        }
    }
}

/// The gap between two covered stretches, when it lasts at least a minute.
fn untracked_gap(
    start: Timestamp,
    end: Timestamp,
    date: Date,
    timezone: &TimeZone,
) -> Option<UntrackedGap> {
    let seconds = end.duration_since(start).as_secs();
    (seconds >= SHORTEST_GAP_SECONDS).then(|| {
        let start_hour = wall_clock_hours(start, date, timezone);
        UntrackedGap {
            start,
            end,
            start_hour,
            end_hour: start_hour.max(wall_clock_hours(end, date, timezone)),
            seconds,
        }
    })
}

fn task_totals(segments: &[OverviewSegment]) -> Vec<TaskTotal> {
    let mut totals: Vec<TaskTotal> = Vec::new();
    for OverviewSegment { task, segment, .. } in segments {
        match totals.iter_mut().find(|total| total.task.id() == task.id()) {
            Some(total) => total.seconds += segment.seconds,
            None => totals.push(TaskTotal {
                task: task.clone(),
                seconds: segment.seconds,
            }),
        }
    }
    totals.sort_by(|left, right| {
        right
            .seconds
            .cmp(&left.seconds)
            .then_with(|| left.task.name().as_str().cmp(right.task.name().as_str()))
            .then_with(|| left.task.id().cmp(&right.task.id()))
    });
    totals
}

fn overview_axis(segments: &[OverviewSegment]) -> HourAxis {
    let start_hour = segments
        .iter()
        .map(|part| part.segment.start_hour.floor() as u32)
        .fold(WORKING_HOURS.start_hour, u32::min);
    let end_hour = segments
        .iter()
        .map(|part| part.segment.end_hour.ceil() as u32)
        .fold(WORKING_HOURS.end_hour, u32::max);
    HourAxis {
        start_hour,
        end_hour,
    }
}

#[cfg(test)]
mod tests;
