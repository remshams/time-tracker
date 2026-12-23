//! Worklogs grouped into local calendar days for the history timeline.
//!
//! A worklog that runs past midnight has one segment on each local day it
//! touches, so a day's total is the sum of its segments. Clients show the
//! days as they come and don't split or sum worklogs themselves (ADR 0049).

use std::ops::RangeInclusive;

use jiff::civil::Date;
use jiff::tz::TimeZone;
use jiff::{Span, Timestamp};
use tracker_domain::calendar::format_date;
use tracker_domain::{WorklogId, WorklogTimes};

use crate::calendar_reports::{CalendarRangeError, day_start};

/// The fewest hours the axis spans, so one short worklog doesn't stretch across the row.
pub const MINIMUM_AXIS_HOURS: u32 = 8;

/// The most local days one worklog fills. Only a mistake makes a worklog this
/// long, such as a start in year 206. It shows its first days, so the wrong
/// start is visible and the worklog can be corrected.
pub const MAXIMUM_WORKLOG_DAYS: usize = 31;

/// The axis without any segments: a working day.
const EMPTY_AXIS: HourAxis = HourAxis {
    start_hour: 9,
    end_hour: 17,
};

/// The days of a task's loaded history, newest first, and one hour axis for all of them.
#[derive(Debug, Clone, PartialEq)]
pub struct WorklogDays {
    pub days: Vec<WorklogDay>,
    pub axis: HourAxis,
}

/// One local calendar day of the history.
#[derive(Debug, Clone, PartialEq)]
pub struct WorklogDay {
    /// The local date, which also identifies the day.
    pub date: Date,
    /// Days between this date and today's local date: 0 today, 1 yesterday,
    /// negative for a date after today.
    pub days_ago: i64,
    /// The sum of the segments' seconds, or `None` for the oldest loaded day
    /// while older worklogs are not loaded, because its total would be partial.
    pub total_seconds: Option<i64>,
    /// Newest start first; segments that start together keep the input order.
    pub segments: Vec<WorklogSegment>,
}

/// The part of one worklog that falls on one local day.
#[derive(Debug, Clone, PartialEq)]
pub struct WorklogSegment {
    pub worklog_id: WorklogId,
    /// The local date of the day this segment belongs to.
    pub date: Date,
    /// Where the segment starts and ends, clamped to its day.
    pub start: Timestamp,
    pub end: Timestamp,
    /// The wall-clock hours of `start` and `end` on the day, from 0 to 24. An
    /// end at the next midnight is 24. On a daylight saving day the hours
    /// follow the clock, and `end_hour` never falls below `start_hour`.
    pub start_hour: f64,
    pub end_hour: f64,
    /// The worklog's whole seconds at `end` minus `offset_seconds`, so the
    /// segments of a whole worklog add up to its whole seconds. This can differ by one
    /// from the whole seconds between `start` and `end`.
    pub seconds: i64,
    /// Whole seconds from the worklog's start to this segment's start. A
    /// running segment's length is the worklog's whole elapsed seconds minus this.
    pub offset_seconds: i64,
    /// Whether the worklog started on an earlier day.
    pub continues_before: bool,
    /// Whether the worklog goes on into a later day.
    pub continues_after: bool,
    /// Whether this segment ends now: the last segment of a running worklog.
    pub running: bool,
}

impl WorklogSegment {
    /// Unique within the history: the worklog ID and the segment's date, such
    /// as `<id>@2026-11-18`.
    pub fn key(&self) -> String {
        format!("{}@{}", self.worklog_id, format_date(self.date))
    }
}

/// A range of whole clock hours. The history shares one axis across its days,
/// so segments line up from one day to the next; the day overview gives each
/// day its own.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct HourAxis {
    pub start_hour: u32,
    pub end_hour: u32,
}

/// A local day whose start or end lies outside the supported instants.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct LocalDateOutOfRange;

impl std::fmt::Display for LocalDateOutOfRange {
    fn fmt(&self, formatter: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        formatter.write_str("A timestamp has no local date in this time zone")
    }
}

impl std::error::Error for LocalDateOutOfRange {}

/// Groups `worklogs` into local days of `timezone`.
///
/// A running worklog, without an end, ends at `now`. An end before the start
/// is invalid data and shows as a moment at the start. A worklog that ends
/// exactly at midnight belongs to the day before only. A worklog that covers
/// more than [`MAXIMUM_WORKLOG_DAYS`] days has segments on its first days only,
/// and the last of them continues after its day. `has_older` says that
/// older worklogs exist but are not loaded, which hides the oldest day's total.
pub fn group_worklog_days(
    worklogs: &[(WorklogId, WorklogTimes)],
    timezone: &TimeZone,
    now: Timestamp,
    has_older: bool,
) -> WorklogDays {
    let today = local_date(now, timezone);
    let mut segments = segments_on_dates(worklogs, timezone, now, Date::MIN..=Date::MAX);
    // A stable sort, so segments that start together keep the input order.
    segments.sort_by(|left, right| {
        right
            .date
            .cmp(&left.date)
            .then(right.start.cmp(&left.start))
    });
    let axis = hour_axis(&segments);
    let mut days: Vec<WorklogDay> = Vec::new();
    for segment in segments {
        match days.last_mut() {
            Some(day) if day.date == segment.date => day.segments.push(segment),
            _ => days.push(WorklogDay {
                date: segment.date,
                days_ago: days_between(segment.date, today),
                total_seconds: None,
                segments: vec![segment],
            }),
        }
    }
    let oldest = days.len().saturating_sub(1);
    for (index, day) in days.iter_mut().enumerate() {
        if !(has_older && index == oldest) {
            day.total_seconds = Some(day.segments.iter().map(|segment| segment.seconds).sum());
        }
    }
    WorklogDays { days, axis }
}

/// The days from `from` to `to`, negative when `to` comes first.
pub(crate) fn days_between(from: Date, to: Date) -> i64 {
    to.duration_since(from).as_hours() / 24
}

/// The segments of `worklogs` that fall on `dates`, in input order, at most
/// [`MAXIMUM_WORKLOG_DAYS`] for each worklog.
///
/// Only the dates in `dates` are walked, so a worklog that started long
/// before them costs no more than one inside them. Each segment keeps the
/// offset and continuation flags it has when the whole worklog is split.
pub(crate) fn segments_on_dates(
    worklogs: &[(WorklogId, WorklogTimes)],
    timezone: &TimeZone,
    now: Timestamp,
    dates: RangeInclusive<Date>,
) -> Vec<WorklogSegment> {
    let mut segments: Vec<WorklogSegment> = Vec::new();
    for (id, times) in worklogs {
        segments.extend(worklog_segments(*id, *times, timezone, now, dates.clone()));
    }
    segments
}

/// Splits one worklog at each local midnight, keeping the first
/// [`MAXIMUM_WORKLOG_DAYS`] of its days in `dates`.
fn worklog_segments(
    id: WorklogId,
    times: WorklogTimes,
    timezone: &TimeZone,
    now: Timestamp,
    dates: RangeInclusive<Date>,
) -> Vec<WorklogSegment> {
    let start = times.start();
    let end = times.end().unwrap_or(now).max(start);
    let first = local_date(start, timezone).max(*dates.start());
    let last = local_date(end, timezone).min(*dates.end());
    // A worklog outside `dates` has a negative count and no segments.
    (0..=days_between(first, last))
        .take(MAXIMUM_WORKLOG_DAYS)
        .filter_map(|offset| {
            let date = first.checked_add(Span::new().try_days(offset).ok()?).ok()?;
            // A date that the time zone skipped has no segment. A day that
            // starts before the earliest supported instant starts with the
            // worklog.
            let from = match day_start(timezone, date) {
                Ok(midnight) => start.max(midnight),
                Err(CalendarRangeError::MissingDay) => return None,
                Err(_) => start,
            };
            let to = next_day_start(timezone, date).map_or(end, |next| end.min(next));
            // An end at midnight leaves nothing on the next day, but a moment
            // still shows on its own day.
            (from < to || start == end).then(|| {
                let start_hour = wall_clock_hours(from, date, timezone);
                let offset_seconds = from.duration_since(start).as_secs();
                WorklogSegment {
                    worklog_id: id,
                    date,
                    start: from,
                    end: to,
                    start_hour,
                    end_hour: start_hour.max(wall_clock_hours(to, date, timezone)),
                    seconds: to.duration_since(start).as_secs() - offset_seconds,
                    offset_seconds,
                    // A segment cut at a midnight has a neighbour on that side.
                    continues_before: from > start,
                    continues_after: to < end,
                    running: times.is_active() && to == end,
                }
            })
        })
        .collect()
}

/// The first instant after `date`, skipping a date the time zone left out.
pub(crate) fn next_day_start(timezone: &TimeZone, date: Date) -> Option<Timestamp> {
    let next = date.tomorrow().ok()?;
    day_start(timezone, next)
        .ok()
        .or_else(|| day_start(timezone, next.tomorrow().ok()?).ok())
}

/// The local date of `at`. Every instant jiff supports has one in every
/// time zone, because jiff keeps instants a day inside its dates.
pub(crate) fn local_date(at: Timestamp, timezone: &TimeZone) -> Date {
    timezone.to_datetime(at).date()
}

/// The wall-clock hours of `at` on `date`; an instant on a later date is 24.
pub(crate) fn wall_clock_hours(at: Timestamp, date: Date, timezone: &TimeZone) -> f64 {
    let local = timezone.to_datetime(at);
    if local.date() > date {
        return 24.0;
    }
    let seconds =
        i32::from(local.hour()) * 3600 + i32::from(local.minute()) * 60 + i32::from(local.second());
    f64::from(seconds) / 3600.0 + f64::from(local.subsec_nanosecond()) / 3_600_000_000_000.0
}

/// Fits the segments, rounded out to whole hours, and widens a short span to
/// the minimum: the start by the larger half, then whatever midnight blocks
/// on one side goes to the other.
fn hour_axis(segments: &[WorklogSegment]) -> HourAxis {
    let Some(first) = segments
        .iter()
        .map(|segment| segment.start_hour)
        .reduce(f64::min)
    else {
        return EMPTY_AXIS;
    };
    let last = segments
        .iter()
        .map(|segment| segment.end_hour)
        .fold(first, f64::max);
    let low = first.floor() as i64;
    let high = last.ceil() as i64;
    let span = (high - low).max(i64::from(MINIMUM_AXIS_HOURS));
    let missing = span - (high - low);
    let earlier = low.min((missing + 1) / 2);
    let end = (high + missing - earlier).min(24);
    HourAxis {
        start_hour: (end - span) as u32,
        end_hour: end as u32,
    }
}

#[cfg(test)]
mod tests {
    use jiff::SignedDuration;
    use proptest::prelude::*;

    use super::*;
    use crate::test_support::local_instants;

    fn at(text: &str) -> Timestamp {
        text.parse().unwrap()
    }

    /// Groups worklogs whose local dates are all in range.
    fn group(
        worklogs: &[(WorklogId, WorklogTimes)],
        timezone: &TimeZone,
        now: Timestamp,
        has_older: bool,
    ) -> WorklogDays {
        group_worklog_days(worklogs, timezone, now, has_older)
    }

    fn id(tag: u128) -> WorklogId {
        WorklogId::from_uuid(uuid::Uuid::from_u128(tag))
    }

    fn date(text: &str) -> Date {
        text.parse().unwrap()
    }

    fn worklog(tag: u128, start: &str, end: Option<&str>) -> (WorklogId, WorklogTimes) {
        (id(tag), WorklogTimes::new(at(start), end.map(at)))
    }

    /// Groups in UTC with the clock at noon on 18 November 2026.
    fn days(worklogs: &[(WorklogId, WorklogTimes)]) -> WorklogDays {
        group(worklogs, &TimeZone::UTC, at("2026-11-18T12:00:00Z"), false)
    }

    fn ids(day: &WorklogDay) -> Vec<WorklogId> {
        day.segments
            .iter()
            .map(|segment| segment.worklog_id)
            .collect()
    }

    fn totals(result: &WorklogDays) -> Vec<Option<i64>> {
        result.days.iter().map(|day| day.total_seconds).collect()
    }

    fn hours(segment: &WorklogSegment) -> (f64, f64) {
        (segment.start_hour, segment.end_hour)
    }

    fn axis(ranges: &[(&str, &str)]) -> (u32, u32) {
        let worklogs: Vec<_> = ranges
            .iter()
            .enumerate()
            .map(|(index, (start, end))| {
                worklog(
                    index as u128,
                    &format!("2026-11-18T{start}:00Z"),
                    Some(&format!("2026-11-18T{end}:00Z")),
                )
            })
            .collect();
        let axis = days(&worklogs).axis;
        (axis.start_hour, axis.end_hour)
    }

    #[test]
    fn groups_by_local_day_newest_first_with_newest_segments_first() {
        let result = days(&[
            worklog(1, "2026-11-18T10:00:00Z", Some("2026-11-18T11:00:00Z")),
            worklog(2, "2026-11-18T08:00:00Z", Some("2026-11-18T08:30:00Z")),
            worklog(3, "2026-11-17T22:30:00Z", Some("2026-11-17T22:45:00Z")),
        ]);
        let dates: Vec<_> = result.days.iter().map(|day| day.date).collect();
        assert_eq!(dates, [date("2026-11-18"), date("2026-11-17")]);
        assert_eq!(ids(&result.days[0]), [id(1), id(2)]);
        assert_eq!(ids(&result.days[1]), [id(3)]);
        assert_eq!(totals(&result), [Some(5400), Some(900)]);
        assert_eq!(
            result
                .days
                .iter()
                .map(|day| day.days_ago)
                .collect::<Vec<_>>(),
            [0, 1]
        );
    }

    #[test]
    fn segment_hours_keep_fractions_of_a_second() {
        let result = days(&[worklog(
            1,
            "2026-11-18T09:00:00.900Z",
            Some("2026-11-18T09:00:01.800Z"),
        )]);
        let (start, end) = hours(&result.days[0].segments[0]);
        assert!((start - (9.0 + 0.9 / 3600.0)).abs() < 1e-12, "{start}");
        assert!((end - (9.0 + 1.8 / 3600.0)).abs() < 1e-12, "{end}");
    }

    #[test]
    fn days_follow_the_time_zone() {
        // 23:30 UTC on the 17th is 00:30 on the 18th in Berlin.
        let result = group(
            &[worklog(
                1,
                "2026-11-17T23:30:00Z",
                Some("2026-11-17T23:45:00Z"),
            )],
            &TimeZone::get("Europe/Berlin").unwrap(),
            at("2026-11-18T12:00:00Z"),
            false,
        );
        assert_eq!(result.days[0].date, date("2026-11-18"));
        assert_eq!(result.days[0].days_ago, 0);
        assert_eq!(hours(&result.days[0].segments[0]), (0.5, 0.75));
    }

    #[test]
    fn segments_that_start_together_keep_the_input_order() {
        let result = days(&[
            worklog(1, "2026-11-18T09:00:00Z", Some("2026-11-18T09:10:00Z")),
            worklog(2, "2026-11-18T09:00:00Z", Some("2026-11-18T09:20:00Z")),
        ]);
        assert_eq!(ids(&result.days[0]), [id(1), id(2)]);
        let reversed = days(&[
            worklog(2, "2026-11-18T09:00:00Z", Some("2026-11-18T09:20:00Z")),
            worklog(1, "2026-11-18T09:00:00Z", Some("2026-11-18T09:10:00Z")),
        ]);
        assert_eq!(ids(&reversed.days[0]), [id(2), id(1)]);
    }

    #[test]
    fn segments_within_a_day_sort_by_start_whatever_the_input_order() {
        let result = days(&[
            worklog(1, "2026-11-18T08:00:00Z", Some("2026-11-18T08:30:00Z")),
            worklog(2, "2026-11-16T09:00:00Z", Some("2026-11-16T10:00:00Z")),
            worklog(3, "2026-11-18T10:00:00Z", Some("2026-11-18T11:00:00Z")),
        ]);
        assert_eq!(ids(&result.days[0]), [id(3), id(1)]);
        assert_eq!(ids(&result.days[1]), [id(2)]);
        assert_eq!(result.days[1].days_ago, 2);
    }

    #[test]
    fn a_date_after_today_counts_back_negative() {
        let result = days(&[
            worklog(1, "2026-11-20T09:00:00Z", Some("2026-11-20T10:00:00Z")),
            worklog(2, "2025-12-31T09:00:00Z", Some("2025-12-31T10:00:00Z")),
        ]);
        assert_eq!(
            result
                .days
                .iter()
                .map(|day| day.days_ago)
                .collect::<Vec<_>>(),
            [-2, 322]
        );
    }

    #[test]
    fn the_oldest_day_hides_its_partial_total_while_older_worklogs_are_unloaded() {
        let logs = [
            worklog(1, "2026-11-18T09:00:00Z", Some("2026-11-18T10:00:00Z")),
            worklog(2, "2026-11-17T09:00:00Z", Some("2026-11-17T09:30:00Z")),
        ];
        let now = at("2026-11-18T12:00:00Z");
        let partial = group(&logs, &TimeZone::UTC, now, true);
        assert_eq!(totals(&partial), [Some(3600), None]);
        assert_eq!(totals(&days(&logs)), [Some(3600), Some(1800)]);
        let only_today = group(&logs[..1], &TimeZone::UTC, now, true);
        assert_eq!(totals(&only_today), [None]);
    }

    #[test]
    fn a_worklog_over_midnight_has_a_segment_with_its_own_key_on_both_days() {
        let result = days(&[worklog(
            1,
            "2026-11-17T23:10:00Z",
            Some("2026-11-18T00:40:00Z"),
        )]);
        let today = &result.days[0].segments[0];
        let yesterday = &result.days[1].segments[0];
        assert_eq!(
            today.key(),
            "00000000-0000-0000-0000-000000000001@2026-11-18"
        );
        assert_eq!(
            yesterday.key(),
            "00000000-0000-0000-0000-000000000001@2026-11-17"
        );
        assert_eq!((today.seconds, yesterday.seconds), (2400, 3000));
        assert_eq!(hours(today), (0.0, 40.0 / 60.0));
        assert_eq!(hours(yesterday), (23.0 + 10.0 / 60.0, 24.0));
        assert_eq!(
            (today.start, today.end),
            (at("2026-11-18T00:00:00Z"), at("2026-11-18T00:40:00Z"))
        );
        assert_eq!(
            (yesterday.start, yesterday.end),
            (at("2026-11-17T23:10:00Z"), at("2026-11-18T00:00:00Z"))
        );
        assert_eq!(
            (today.continues_before, today.continues_after),
            (true, false)
        );
        assert_eq!(
            (yesterday.continues_before, yesterday.continues_after),
            (false, true)
        );
        assert_eq!((today.offset_seconds, yesterday.offset_seconds), (3000, 0));
        assert_eq!(totals(&result), [Some(2400), Some(3000)]);
        assert_eq!(
            result.axis,
            HourAxis {
                start_hour: 0,
                end_hour: 24
            }
        );
    }

    #[test]
    fn a_worklog_over_several_days_has_a_segment_on_each_day() {
        let result = days(&[worklog(
            1,
            "2026-11-16T22:00:00Z",
            Some("2026-11-18T02:00:00Z"),
        )]);
        assert_eq!(totals(&result), [Some(7200), Some(86_400), Some(7200)]);
        let middle = &result.days[1].segments[0];
        assert!(middle.continues_before && middle.continues_after);
        assert_eq!(hours(middle), (0.0, 24.0));
        assert_eq!(middle.offset_seconds, 7200);
    }

    #[test]
    fn a_worklog_longer_than_the_limit_shows_its_first_days() {
        let result = days(&[worklog(
            1,
            "0206-11-18T09:00:00Z",
            Some("2026-11-18T10:00:00Z"),
        )]);
        assert_eq!(result.days.len(), MAXIMUM_WORKLOG_DAYS);
        let first = &result.days[MAXIMUM_WORKLOG_DAYS - 1].segments[0];
        assert_eq!(first.date, date("0206-11-18"));
        assert!(!first.continues_before);
        let last = &result.days[0].segments[0];
        assert_eq!(last.date, date("0206-12-18"));
        assert_eq!(last.seconds, 86_400);
        assert!(last.continues_after);
    }

    #[test]
    fn a_running_worklog_longer_than_the_limit_has_no_running_segment() {
        let result = days(&[worklog(1, "0206-11-18T09:00:00Z", None)]);
        assert_eq!(result.days.len(), MAXIMUM_WORKLOG_DAYS);
        assert!(result.days.iter().all(|day| !day.segments[0].running));
    }

    #[test]
    fn a_worklog_of_exactly_the_limit_keeps_every_day() {
        let result = days(&[worklog(1, "2026-10-19T09:00:00Z", None)]);
        assert_eq!(result.days.len(), MAXIMUM_WORKLOG_DAYS);
        assert!(result.days[0].segments[0].running);
        assert_eq!(result.days[0].days_ago, 0);
    }

    #[test]
    fn segments_on_dates_keep_only_those_dates_as_the_whole_split_has_them() {
        let worklogs = [
            worklog(1, "2026-11-15T22:00:00Z", None),
            worklog(2, "2026-11-14T08:00:00Z", Some("2026-11-14T09:00:00Z")),
        ];
        let now = at("2026-11-18T12:00:00Z");
        let window = date("2026-11-16")..=date("2026-11-17");
        let segments = segments_on_dates(&worklogs, &TimeZone::UTC, now, window);
        let whole = segments_on_dates(&worklogs, &TimeZone::UTC, now, Date::MIN..=Date::MAX);
        assert_eq!(segments, whole[1..3]);
        assert!(segments.iter().all(|segment| segment.continues_before
            && segment.continues_after
            && !segment.running));
        assert_eq!(segments[0].offset_seconds, 7200);
        assert!(whole[3].running && !whole[3].continues_after);
        assert!(!whole[0].continues_before && whole[0].continues_after);
    }

    #[test]
    fn a_worklog_that_ends_at_midnight_stays_on_its_day() {
        let result = days(&[worklog(
            1,
            "2026-11-17T22:00:00Z",
            Some("2026-11-18T00:00:00Z"),
        )]);
        assert_eq!(result.days.len(), 1);
        let segment = &result.days[0].segments[0];
        assert_eq!(segment.date, date("2026-11-17"));
        assert_eq!(segment.end_hour, 24.0);
        assert!(!segment.continues_after);
    }

    #[test]
    fn a_moment_at_midnight_stays_on_its_day() {
        let result = days(&[worklog(
            1,
            "2026-11-18T00:00:00Z",
            Some("2026-11-18T00:00:00Z"),
        )]);
        assert_eq!(result.days.len(), 1);
        assert_eq!(result.days[0].date, date("2026-11-18"));
        assert_eq!(result.days[0].segments[0].seconds, 0);
        assert_eq!(hours(&result.days[0].segments[0]), (0.0, 0.0));
    }

    #[test]
    fn a_running_worklog_ends_now_and_only_its_last_segment_runs() {
        let result = group(
            &[worklog(1, "2026-11-17T23:10:00Z", None)],
            &TimeZone::UTC,
            at("2026-11-18T00:05:30Z"),
            false,
        );
        let today = &result.days[0].segments[0];
        let yesterday = &result.days[1].segments[0];
        assert_eq!((today.running, yesterday.running), (true, false));
        assert_eq!((today.seconds, yesterday.seconds), (330, 3000));
        assert_eq!(today.end, at("2026-11-18T00:05:30Z"));
        assert!((today.end_hour - 5.5 / 60.0).abs() < 1e-9);
    }

    #[test]
    fn only_the_running_day_total_grows_with_the_clock() {
        let logs = [
            worklog(1, "2026-11-17T23:00:00Z", None),
            worklog(2, "2026-11-17T20:00:00Z", Some("2026-11-17T21:00:00Z")),
        ];
        let before = group(&logs, &TimeZone::UTC, at("2026-11-18T01:00:00Z"), false);
        let after = group(&logs, &TimeZone::UTC, at("2026-11-18T01:01:00Z"), false);
        assert_eq!(totals(&before), [Some(3600), Some(7200)]);
        assert_eq!(totals(&after), [Some(3660), Some(7200)]);
    }

    #[test]
    fn a_running_end_before_the_start_is_the_start() {
        let result = group(
            &[worklog(1, "2026-11-18T09:00:00Z", None)],
            &TimeZone::UTC,
            at("2026-11-18T08:00:00Z"),
            false,
        );
        let segment = &result.days[0].segments[0];
        assert_eq!(segment.seconds, 0);
        assert!(segment.running);
        assert_eq!(hours(segment), (9.0, 9.0));
    }

    #[test]
    fn an_end_before_the_start_shows_as_a_moment_on_the_start_day() {
        let result = days(&[worklog(
            1,
            "2026-11-18T09:00:00Z",
            Some("2026-11-17T09:00:00Z"),
        )]);
        assert_eq!(result.days.len(), 1);
        let segment = &result.days[0].segments[0];
        assert_eq!(segment.date, date("2026-11-18"));
        assert_eq!(
            (segment.seconds, segment.start, segment.end),
            (0, at("2026-11-18T09:00:00Z"), at("2026-11-18T09:00:00Z"))
        );
        assert_eq!(hours(segment), (9.0, 9.0));
    }

    #[test]
    fn segments_sit_at_their_wall_clock_hours_on_daylight_saving_days() {
        // Berlin moved its clocks back from 03:00 to 02:00 on 25 October 2026.
        let berlin = TimeZone::get("Europe/Berlin").unwrap();
        let now = at("2026-10-25T12:00:00Z");
        let after = group(
            &[worklog(
                1,
                "2026-10-25T09:00:00Z",
                Some("2026-10-25T10:30:00Z"),
            )],
            &berlin,
            now,
            false,
        );
        let segment = &after.days[0].segments[0];
        assert_eq!(hours(segment), (10.0, 11.5));
        assert_eq!(segment.seconds, 5400);
        // 02:30 summer time to 02:30 winter time is an hour on the clock's same reading.
        let repeated = group(
            &[worklog(
                1,
                "2026-10-25T00:30:00Z",
                Some("2026-10-25T01:30:00Z"),
            )],
            &berlin,
            now,
            false,
        );
        let segment = &repeated.days[0].segments[0];
        assert_eq!(hours(segment), (2.5, 2.5));
        assert_eq!(segment.seconds, 3600);
        // A worklog that ends during the repeated hour, before its own wall-clock start.
        let backwards = group(
            &[worklog(
                1,
                "2026-10-25T00:50:00Z",
                Some("2026-10-25T01:10:00Z"),
            )],
            &berlin,
            now,
            false,
        );
        assert_eq!(
            hours(&backwards.days[0].segments[0]),
            (2.0 + 50.0 / 60.0, 2.0 + 50.0 / 60.0)
        );
    }

    #[test]
    fn daylight_saving_days_total_their_real_length() {
        let berlin = TimeZone::get("Europe/Berlin").unwrap();
        for (start, end, seconds) in [
            // 24 October 22:00 to 26 October 01:00 local; 25 October has 25 hours.
            ("2026-10-24T20:00:00Z", "2026-10-26T00:00:00Z", 25 * 3600),
            // 28 March 22:00 to 30 March 01:00 local; 29 March has 23 hours.
            ("2026-03-28T21:00:00Z", "2026-03-29T23:00:00Z", 23 * 3600),
        ] {
            let result = group(
                &[worklog(1, start, Some(end))],
                &berlin,
                at("2026-11-18T12:00:00Z"),
                false,
            );
            assert_eq!(result.days.len(), 3);
            assert_eq!(result.days[1].total_seconds, Some(seconds));
            assert_eq!(hours(&result.days[1].segments[0]), (0.0, 24.0));
        }
    }

    #[test]
    fn a_date_the_time_zone_skipped_has_no_day() {
        // Samoa skipped 30 December 2011: 23:00 on the 29th was followed by 00:00 on the 31st.
        let result = group(
            &[worklog(
                1,
                "2011-12-30T09:00:00Z",
                Some("2011-12-30T10:30:00Z"),
            )],
            &TimeZone::get("Pacific/Apia").unwrap(),
            at("2011-12-31T12:00:00Z"),
            false,
        );
        let dates: Vec<_> = result.days.iter().map(|day| day.date).collect();
        assert_eq!(dates, [date("2011-12-31"), date("2011-12-29")]);
        assert_eq!(totals(&result), [Some(1800), Some(3600)]);
        assert_eq!(result.days[1].segments[0].end, at("2011-12-30T10:00:00Z"));
    }

    #[test]
    fn the_running_segment_carries_its_offset_for_a_live_timer() {
        // 22:00 UTC is 23:00 in Berlin, so today's segment starts an hour into the worklog.
        let result = group(
            &[worklog(1, "2026-11-09T22:00:00Z", None)],
            &TimeZone::get("Europe/Berlin").unwrap(),
            at("2026-11-10T12:00:00Z"),
            false,
        );
        let today = &result.days[0].segments[0];
        assert_eq!(today.offset_seconds, 3600);
        assert_eq!(today.seconds, 13 * 3600);
        assert!(today.running);
        let yesterday = &result.days[1].segments[0];
        assert!(!yesterday.running);
        assert!(yesterday.continues_after);
    }

    #[test]
    fn the_live_timer_agrees_with_the_running_segment_when_the_start_has_a_fraction() {
        // Half a second before midnight, so yesterday's part is shorter than a second.
        let start = at("2026-11-17T23:59:59.500Z");
        let now = at("2026-11-18T00:00:00.600Z");
        let result = group(
            &[(id(1), WorklogTimes::new(start, None))],
            &TimeZone::UTC,
            now,
            false,
        );
        let today = &result.days[0].segments[0];
        let elapsed = (now - start).as_secs();
        assert_eq!(today.seconds, elapsed - today.offset_seconds);
        let total: i64 = totals(&result).into_iter().flatten().sum();
        assert_eq!(
            total, elapsed,
            "the segments add up to the worklog's whole seconds"
        );
    }

    #[test]
    fn instants_at_the_supported_limits_have_local_days() {
        // jiff keeps its instants a day inside its dates, so each has a local date.
        let tokyo = TimeZone::get("Asia/Tokyo").unwrap();
        let last = Timestamp::MAX;
        let result = group(
            &[(
                id(1),
                WorklogTimes::new(last - SignedDuration::from_hours(1), None),
            )],
            &tokyo,
            last,
            false,
        );
        assert_eq!(result.days[0].date, Date::MAX);
        assert_eq!(result.days[0].segments[0].end, last);
        assert_eq!(totals(&result), [Some(3600)]);

        // The first local day in New York starts before the earliest instant,
        // so its segment starts with the worklog.
        let new_york = TimeZone::get("America/New_York").unwrap();
        let first = Timestamp::MIN;
        let result = group(
            &[(
                id(2),
                WorklogTimes::new(first, Some(first + SignedDuration::from_hours(1))),
            )],
            &new_york,
            first + SignedDuration::from_hours(2),
            false,
        );
        assert_eq!(result.days[0].date, Date::MIN);
        assert_eq!(result.days[0].segments[0].start, first);
        assert_eq!(totals(&result), [Some(3600)]);
    }

    #[test]
    fn the_range_error_names_the_problem() {
        assert_eq!(
            LocalDateOutOfRange.to_string(),
            "A timestamp has no local date in this time zone"
        );
    }

    #[test]
    fn a_worklog_on_the_last_supported_date_has_one_day() {
        let result = group(
            &[worklog(1, "9999-12-30T21:00:00.999999999Z", None)],
            &TimeZone::UTC,
            Timestamp::MAX,
            false,
        );
        assert_eq!(totals(&result), [Some(3600)]);
    }

    #[test]
    fn no_worklogs_have_no_days_and_a_working_day_axis() {
        let result = days(&[]);
        assert!(result.days.is_empty());
        assert_eq!(
            result.axis,
            HourAxis {
                start_hour: 9,
                end_hour: 17
            }
        );
    }

    #[test]
    fn the_axis_fits_the_segments_rounded_out_to_whole_hours() {
        assert_eq!(axis(&[("07:45", "12:00"), ("13:10", "19:20")]), (7, 20));
    }

    #[test]
    fn short_axes_widen_to_eight_hours_earlier_first() {
        assert_eq!(axis(&[("10:15", "11:30")]), (7, 15));
        assert_eq!(
            axis(&[("00:30", "01:00")]),
            (0, 8),
            "the start stops at midnight"
        );
        assert_eq!(
            axis(&[("22:00", "23:30")]),
            (16, 24),
            "the end stops at midnight"
        );
        assert_eq!(
            axis(&[("10:00", "11:00")]),
            (6, 14),
            "an odd gap widens the start more"
        );
        assert_eq!(axis(&[("10:00", "10:00")]), (6, 14));
    }

    #[test]
    fn wide_axes_keep_their_range() {
        assert_eq!(axis(&[("06:00", "14:00")]), (6, 14));
        assert_eq!(axis(&[("00:00", "23:59")]), (0, 24));
        assert_eq!(axis(&[("08:00", "19:00")]), (8, 19));
    }

    /// In milliseconds.
    const FIVE_DAYS: i64 = 432_000_000;

    /// Checks everything a client relies on when it draws the days: each
    /// worklog's segments follow each other from its start to its end, sit on
    /// their own days and inside the axis, and add up to the totals.
    fn assert_days_cover(
        worklogs: &[(WorklogId, WorklogTimes)],
        timezone: &TimeZone,
        now: Timestamp,
    ) {
        let result = group(worklogs, timezone, now, false);
        assert!(
            result
                .days
                .is_sorted_by(|left, right| left.date > right.date)
        );
        let mut seconds = 0;
        for (id, times) in worklogs {
            let end = times.end().unwrap_or(now);
            let segments: Vec<_> = result
                .days
                .iter()
                .rev()
                .flat_map(|day| &day.segments)
                .filter(|segment| segment.worklog_id == *id)
                .collect();
            let (first, last) = (segments[0], segments[segments.len() - 1]);
            assert_eq!((first.start, last.end), (times.start(), end));
            assert!(!first.continues_before && !last.continues_after);
            assert_eq!(last.running, times.is_active());
            for pair in segments.windows(2) {
                assert_eq!(pair[0].end, pair[1].start);
                assert!(pair[0].continues_after && pair[1].continues_before);
                assert!(!pair[0].running);
            }
            for segment in &segments {
                let last_instant = segment.end - SignedDuration::from_nanos(1);
                assert_eq!(local_date(segment.start, timezone), segment.date);
                assert_eq!(local_date(last_instant, timezone), segment.date);
                assert!(f64::from(result.axis.start_hour) <= segment.start_hour);
                assert!(segment.start_hour <= segment.end_hour);
                assert!(segment.end_hour <= f64::from(result.axis.end_hour));
            }
            let whole = end.duration_since(times.start()).as_secs();
            let sum: i64 = segments.iter().map(|segment| segment.seconds).sum();
            assert_eq!(sum, whole);
            seconds += whole;
        }
        let totals: i64 = result.days.iter().filter_map(|day| day.total_seconds).sum();
        assert_eq!(totals, seconds);
        assert!(result.axis.end_hour <= 24);
        assert!(result.axis.end_hour - result.axis.start_hour >= MINIMUM_AXIS_HOURS);
    }

    proptest! {
        #[test]
        fn segments_cover_every_worklog_in_every_time_zone(
            (timezone, first) in local_instants(),
            // Milliseconds from the first start to a start, and from there to the end.
            spans in prop::collection::vec((0..FIVE_DAYS, 1..FIVE_DAYS), 1..5),
            running in any::<bool>(),
        ) {
            let after = |at: Timestamp, milliseconds| at + SignedDuration::from_millis(milliseconds);
            let worklogs: Vec<_> = spans
                .iter()
                .enumerate()
                .map(|(index, (delay, length))| {
                    let start = after(first, *delay);
                    let end = (!running || index > 0).then(|| after(start, *length));
                    (id(index as u128), WorklogTimes::new(start, end))
                })
                .collect();
            assert_days_cover(&worklogs, &timezone, after(first, FIVE_DAYS));
        }
    }
}
