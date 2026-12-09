//! The day overview: the last seven local days of worklogs across all tasks.
//!
//! The core splits the worklogs at midnight with [`group_worklog_days`] and
//! adds what the overview shows around the timeline: the gaps, the totals per
//! task, the hour axis and the day facts. Clients draw the days as they come
//! and don't split, sum or measure worklogs themselves (ADR 0052).

use std::collections::HashMap;

use chrono::{DateTime, Days, NaiveDate, Utc};
use chrono_tz::Tz;
use tracker_domain::{Task, WorklogId, WorklogTimes};

use crate::TaskWorklog;
use crate::worklog_days::{
    HourAxis, LocalDateOutOfRange, WorklogSegment, group_worklog_days, local_date, next_day_start,
    wall_clock_hours,
};

/// How many local days the overview shows, today included.
pub const OVERVIEW_DAYS: u64 = 7;

/// Untracked time shorter than this doesn't show as a gap.
pub const SHORTEST_GAP_SECONDS: i64 = 60;

/// The hours the axis always covers, so a short day still reads as a working day.
const WORKING_HOURS: HourAxis = HourAxis {
    start_hour: 8,
    end_hour: 18,
};

/// The overview's days, oldest first, with today last.
#[derive(Debug, Clone, PartialEq)]
pub struct DayOverview {
    pub days: Vec<OverviewDay>,
}

/// One local day of the overview.
#[derive(Debug, Clone, PartialEq)]
pub struct OverviewDay {
    pub date: NaiveDate,
    /// The sum of the segments' seconds. Worklogs of different tasks that
    /// overlap each count, so this equals the sum of the task totals.
    pub total_seconds: i64,
    /// Oldest start first; segments that start together keep the read order.
    pub segments: Vec<OverviewSegment>,
    /// Untracked stretches of at least [`SHORTEST_GAP_SECONDS`] between the
    /// first start and the last end, oldest first.
    pub gaps: Vec<UntrackedGap>,
    /// Longest first, then by task name and ID.
    pub task_totals: Vec<TaskTotal>,
    /// Each day has its own axis: the hours with segments, rounded out to
    /// whole hours, and at least 08:00 to 18:00.
    pub axis: HourAxis,
    /// The earliest segment start, or `None` without segments.
    pub first_start: Option<DateTime<Utc>>,
    /// The latest segment end, which is now while tracking runs on this day.
    pub last_end: Option<DateTime<Utc>>,
    /// Seconds in which at least one worklog ran: the total without the
    /// time that overlapping worklogs count twice.
    pub tracked_seconds: i64,
    /// Seconds between the first start and the last end in which no
    /// worklog ran, short stretches included.
    pub untracked_seconds: i64,
}

/// A worklog's part on one day and the task it belongs to.
#[derive(Debug, Clone, PartialEq)]
pub struct OverviewSegment {
    pub task: Task,
    pub segment: WorklogSegment,
}

/// Untracked time between two worklogs.
#[derive(Debug, Clone, PartialEq)]
pub struct UntrackedGap {
    pub start: DateTime<Utc>,
    pub end: DateTime<Utc>,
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
    timezone: Tz,
    now: DateTime<Utc>,
) -> Result<(DateTime<Utc>, DateTime<Utc>), LocalDateOutOfRange> {
    let today = local_date(now, timezone)?;
    let before_oldest = today
        .checked_sub_days(Days::new(OVERVIEW_DAYS))
        .ok_or(LocalDateOutOfRange)?;
    let from = next_day_start(timezone, before_oldest).ok_or(LocalDateOutOfRange)?;
    let to = next_day_start(timezone, today).ok_or(LocalDateOutOfRange)?;
    Ok((from, to))
}

/// Builds the overview's days from the worklogs that
/// [`day_overview_range`] selects.
///
/// A running worklog ends at `now`. A worklog that crosses midnight has a
/// segment on each day, and each day counts only its own part. Parts on days
/// outside the overview are dropped.
pub fn day_overview(
    worklogs: &[TaskWorklog],
    timezone: Tz,
    now: DateTime<Utc>,
) -> Result<DayOverview, LocalDateOutOfRange> {
    let today = local_date(now, timezone)?;
    let times: Vec<(WorklogId, WorklogTimes)> = worklogs
        .iter()
        .map(|row| (row.worklog.id(), row.worklog.times()))
        .collect();
    let tasks: HashMap<WorklogId, &Task> = worklogs
        .iter()
        .map(|row| (row.worklog.id(), &row.task))
        .collect();
    let mut grouped = group_worklog_days(&times, timezone, now, false)?.days;
    (0..OVERVIEW_DAYS)
        .rev()
        .map(|days_ago| {
            let date = today
                .checked_sub_days(Days::new(days_ago))
                .ok_or(LocalDateOutOfRange)?;
            let segments = grouped
                .iter()
                .position(|day| day.date == date)
                .map_or_else(Vec::new, |index| grouped.swap_remove(index).segments);
            Ok(overview_day(date, segments, &tasks, timezone))
        })
        .collect::<Result<_, _>>()
        .map(|days| DayOverview { days })
}

fn overview_day(
    date: NaiveDate,
    mut segments: Vec<WorklogSegment>,
    tasks: &HashMap<WorklogId, &Task>,
    timezone: Tz,
) -> OverviewDay {
    // A stable sort, so segments that start together keep the read order.
    segments.sort_by_key(|segment| segment.start);
    let segments: Vec<OverviewSegment> = segments
        .into_iter()
        .map(|segment| OverviewSegment {
            task: tasks[&segment.worklog_id].clone(),
            segment,
        })
        .collect();
    let total_seconds = segments.iter().map(|part| part.segment.seconds).sum();
    let coverage = Coverage::of(&segments, date, timezone);
    OverviewDay {
        date,
        total_seconds,
        gaps: coverage.gaps,
        task_totals: task_totals(&segments),
        axis: overview_axis(&segments),
        first_start: segments.first().map(|part| part.segment.start),
        last_end: segments.iter().map(|part| part.segment.end).max(),
        tracked_seconds: total_seconds - coverage.overlap_seconds,
        untracked_seconds: coverage.untracked_seconds,
        segments,
    }
}

/// How the segments of one day cover its time.
struct Coverage {
    gaps: Vec<UntrackedGap>,
    untracked_seconds: i64,
    overlap_seconds: i64,
}

impl Coverage {
    /// Walks the segments in start order and measures, before each one, the
    /// time that no earlier segment covers and the time it shares with them.
    /// One of the two is always zero.
    fn of(segments: &[OverviewSegment], date: NaiveDate, timezone: Tz) -> Self {
        let mut coverage = Self {
            gaps: Vec::new(),
            untracked_seconds: 0,
            overlap_seconds: 0,
        };
        let mut covered_until: Option<DateTime<Utc>> = None;
        for OverviewSegment { segment, .. } in segments {
            if let Some(until) = covered_until {
                coverage.overlap_seconds += (segment.end.min(until) - segment.start)
                    .num_seconds()
                    .max(0);
                coverage.untracked(until, segment.start, date, timezone);
            }
            covered_until = Some(covered_until.map_or(segment.end, |until| until.max(segment.end)));
        }
        coverage
    }

    fn untracked(
        &mut self,
        start: DateTime<Utc>,
        end: DateTime<Utc>,
        date: NaiveDate,
        timezone: Tz,
    ) {
        let seconds = (end - start).num_seconds().max(0);
        self.untracked_seconds += seconds;
        if seconds >= SHORTEST_GAP_SECONDS {
            let start_hour = wall_clock_hours(start, date, timezone);
            self.gaps.push(UntrackedGap {
                start,
                end,
                start_hour,
                end_hour: start_hour.max(wall_clock_hours(end, date, timezone)),
                seconds,
            });
        }
    }
}

fn task_totals(segments: &[OverviewSegment]) -> Vec<TaskTotal> {
    let mut totals: Vec<TaskTotal> = Vec::new();
    for OverviewSegment { task, segment } in segments {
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
