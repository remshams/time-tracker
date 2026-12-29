//! Worklog correction rules for the write and for the preview a client shows while the user edits.
//!
//! [`check_worklog_correction`] is the one check: the correction write runs it
//! before storing, and [`preview_worklog_correction`] runs it on every edit, so
//! the preview and the write apply the same time rules to the same values
//! (ADR 0049). The write can still fail for reasons the preview doesn't see,
//! such as a worklog that changed or an overlap with another worklog.

use jiff::civil::{Date, Time};
use jiff::tz::{AmbiguousOffset, TimeZone};
use jiff::{SignedDuration, Timestamp};
use tracker_domain::{WorklogCorrectionError, WorklogTimes};

use crate::timestamps::{canonical_timestamp, canonical_worklog_times};

/// Checks replacement times against the original at UTC microsecond precision.
///
/// Sub-microsecond
/// digits are dropped before the check, so a replacement whose end is less
/// than a microsecond after its start has no duration.
pub fn check_worklog_correction(
    original: WorklogTimes,
    replacement: WorklogTimes,
    occurred_at: Timestamp,
) -> Result<(), WorklogCorrectionError> {
    canonical_worklog_times(original).validate_correction(
        canonical_worklog_times(replacement),
        canonical_timestamp(occurred_at),
    )
}

/// A new value for one end of a worklog, as the user entered it.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum CorrectionInstant<'a> {
    /// A local date as `YYYY-MM-DD` and a time as `H:MM` or `HH:MM`, in the
    /// preview's time zone. Surrounding spaces are ignored.
    Local { date: &'a str, time: &'a str },
    /// An instant a client already resolved, such as a date picker's value.
    At(Timestamp),
}

/// Why local date and time fields name no instant.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum LocalTimeError {
    /// The fields don't match `YYYY-MM-DD` and `HH:MM`, or name no calendar
    /// date or time, or a time after the last supported instant.
    Unreadable,
    /// The clocks skipped this time on this date, for example 02:30 when
    /// daylight saving time starts at 02:00.
    Skipped,
}

/// What stops a correction.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum CorrectionProblem {
    Start(LocalTimeError),
    End(LocalTimeError),
    Rule(WorklogCorrectionError),
}

/// The values a correction dialog shows while the user edits.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct CorrectionPreview {
    /// The canonical start the write would send, or `None` while unreadable.
    pub start: Option<Timestamp>,
    /// The canonical end the write would send. `None` for a running worklog
    /// or while unreadable.
    pub end: Option<Timestamp>,
    /// Whole seconds from start to end, or to `now` for a running worklog.
    /// Negative when the end comes first; `None` while either is unreadable.
    pub duration_seconds: Option<i64>,
    /// The first problem, or `None` when these times pass the time rules the
    /// write checks at `now`. The write can still reject a worklog that
    /// changed meanwhile or an overlap.
    pub problem: Option<CorrectionProblem>,
}

impl CorrectionInstant<'_> {
    /// Resolves the value in `timezone`; a repeated local time takes the
    /// offset of `replaced`, the instant this value replaces.
    fn resolve(
        self,
        timezone: &TimeZone,
        replaced: Timestamp,
    ) -> Result<Timestamp, LocalTimeError> {
        match self {
            Self::Local { date, time } => local_minute(timezone, date, time, replaced),
            Self::At(at) => Ok(canonical_timestamp(at)),
        }
    }
}

/// Resolves the edited start and end of `original`.
///
/// `None` keeps the original value with its seconds and fraction. A running
/// original keeps running unless `end` is given, which the correction rules
/// then reject. Problems come in field order: the start's fields, the end's
/// fields, then the rules the write enforces, checked against `now`.
pub fn preview_worklog_correction(
    original: WorklogTimes,
    start: Option<CorrectionInstant<'_>>,
    end: Option<CorrectionInstant<'_>>,
    timezone: &TimeZone,
    now: Timestamp,
) -> CorrectionPreview {
    let original = canonical_worklog_times(original);
    let start = start.map_or(Ok(original.start()), |value| {
        value.resolve(timezone, original.start())
    });
    let end = end.map_or(Ok(original.end()), |value| {
        value
            .resolve(timezone, original.end().unwrap_or(original.start()))
            .map(Some)
    });
    let now = canonical_timestamp(now);
    let problem = match (start, end) {
        (Err(error), _) => Some(CorrectionProblem::Start(error)),
        (_, Err(error)) => Some(CorrectionProblem::End(error)),
        (Ok(start), Ok(end)) => {
            check_worklog_correction(original, WorklogTimes::new(start, end), now)
                .err()
                .map(CorrectionProblem::Rule)
        }
    };
    let duration_seconds = match (start, end) {
        (Ok(start), Ok(end)) => Some(end.unwrap_or(now).duration_since(start).as_secs()),
        _ => None,
    };
    CorrectionPreview {
        start: start.ok(),
        end: end.ok().flatten(),
        duration_seconds,
        problem,
    }
}

/// The start to store for a `chosen` whole minute: the end of the task's
/// previous worklog if it lies in that minute, otherwise `chosen`.
///
/// Clients show times without seconds. Without this, a worklog that starts in
/// the minute in which the previous one ends would overlap it by seconds that
/// nobody sees. A `chosen` time with seconds means exactly that time.
/// `neighbors` are the task's other worklogs around the minute.
pub fn start_after_neighbor(chosen: Timestamp, neighbors: &[WorklogTimes]) -> Timestamp {
    neighbors
        .iter()
        .filter_map(WorklogTimes::end)
        .filter(|end| is_in_chosen_minute(chosen, *end))
        .max()
        .unwrap_or(chosen)
}

/// The end to store for a `chosen` whole minute: the start of the task's next
/// worklog if it lies in that minute, otherwise `chosen`. It mirrors
/// [`start_after_neighbor`], so no gap of hidden seconds stays open.
pub fn end_before_neighbor(chosen: Timestamp, neighbors: &[WorklogTimes]) -> Timestamp {
    neighbors
        .iter()
        .map(WorklogTimes::start)
        .filter(|start| is_in_chosen_minute(chosen, *start))
        .min()
        .unwrap_or(chosen)
}

/// The range `[from, to)` of worklogs to read as the neighbors of `chosen`.
pub fn neighbor_range(chosen: Timestamp) -> (Timestamp, Timestamp) {
    (
        chosen,
        chosen.saturating_add(MINUTE).unwrap_or(Timestamp::MAX),
    )
}

const MINUTE: SignedDuration = SignedDuration::from_mins(1);

/// Whether `chosen` is a whole minute and `at` lies in it.
fn is_in_chosen_minute(chosen: Timestamp, at: Timestamp) -> bool {
    chosen.as_duration().as_nanos() % MINUTE.as_nanos() == 0
        && (SignedDuration::ZERO..MINUTE).contains(&at.duration_since(chosen))
}

/// Reads local date and time fields as an instant in `timezone`.
///
/// A time that occurs twice, when the clocks go back, is the occurrence with
/// the offset of `replaced`, so editing the minutes of a worklog in the
/// repeated hour keeps it there. Otherwise it is the first occurrence.
pub fn local_minute(
    timezone: &TimeZone,
    date: &str,
    time: &str,
    replaced: Timestamp,
) -> Result<Timestamp, LocalTimeError> {
    let date = parse_date(date.trim()).ok_or(LocalTimeError::Unreadable)?;
    let time = parse_time(time.trim()).ok_or(LocalTimeError::Unreadable)?;
    let ambiguous = timezone.to_ambiguous_timestamp(date.to_datetime(time));
    let at = match ambiguous.offset() {
        AmbiguousOffset::Unambiguous { .. } => ambiguous.compatible(),
        AmbiguousOffset::Fold { after, .. } => {
            if timezone.to_offset(replaced) == after {
                ambiguous.later()
            } else {
                ambiguous.earlier()
            }
        }
        AmbiguousOffset::Gap { .. } => return Err(LocalTimeError::Skipped),
    };
    at.map_err(|_| LocalTimeError::Unreadable)
}

fn parse_date(text: &str) -> Option<Date> {
    let mut parts = text.split('-');
    let year = number(parts.next()?, 4..=4)?;
    let month = number(parts.next()?, 2..=2)?;
    let day = number(parts.next()?, 2..=2)?;
    if parts.next().is_some() {
        return None;
    }
    Date::new(
        i16::try_from(year).ok()?,
        i8::try_from(month).ok()?,
        i8::try_from(day).ok()?,
    )
    .ok()
}

fn parse_time(text: &str) -> Option<Time> {
    let (hour, minute) = text.split_once(':')?;
    let hour = i8::try_from(number(hour, 1..=2)?).ok()?;
    let minute = i8::try_from(number(minute, 2..=2)?).ok()?;
    Time::new(hour, minute, 0, 0).ok()
}

/// Reads ASCII digits whose count lies in `digits`.
fn number(text: &str, digits: std::ops::RangeInclusive<usize>) -> Option<u32> {
    if !digits.contains(&text.len()) || !text.bytes().all(|byte| byte.is_ascii_digit()) {
        return None;
    }
    text.parse().ok()
}

#[cfg(test)]
mod tests {
    use proptest::prelude::*;
    use tracker_domain::calendar::format_date;

    use super::*;
    use crate::test_support::local_instants;

    fn at(text: &str) -> Timestamp {
        text.parse().unwrap()
    }

    fn local(date: &'static str, time: &'static str) -> Option<CorrectionInstant<'static>> {
        Some(CorrectionInstant::Local { date, time })
    }

    fn completed() -> WorklogTimes {
        WorklogTimes::new(
            at("2026-11-18T09:00:12.345678Z"),
            Some(at("2026-11-18T10:00:00Z")),
        )
    }

    const NOW: &str = "2026-11-18T12:00:00Z";

    fn preview(
        original: WorklogTimes,
        start: Option<CorrectionInstant<'static>>,
        end: Option<CorrectionInstant<'static>>,
    ) -> CorrectionPreview {
        preview_worklog_correction(original, start, end, &TimeZone::UTC, at(NOW))
    }

    #[test]
    fn the_check_needs_a_positive_canonical_duration() {
        // f7f8ace6: an end less than a microsecond after the start has no duration once stored.
        let original =
            WorklogTimes::new(at("2026-11-18T09:00:00Z"), Some(at("2026-11-18T10:00:00Z")));
        let replacement = WorklogTimes::new(
            at("2026-11-18T09:30:00.000001100Z"),
            Some(at("2026-11-18T09:30:00.000001900Z")),
        );
        assert_eq!(
            check_worklog_correction(original, replacement, at(NOW)),
            Err(WorklogCorrectionError::ZeroDuration)
        );
    }

    #[test]
    fn the_check_compares_the_operation_time_at_microsecond_precision() {
        let original = WorklogTimes::new(at("2026-11-18T09:00:00Z"), None);
        let replacement = WorklogTimes::new(at("2026-11-18T11:00:00.000000500Z"), None);
        assert_eq!(
            check_worklog_correction(original, replacement, at("2026-11-18T11:00:00.000000100Z")),
            Ok(()),
            "both sides drop the same sub-microsecond digits"
        );
    }

    #[test]
    fn the_last_instant_previews_without_a_panic() {
        let last = Timestamp::MAX;
        let result = preview_worklog_correction(
            completed(),
            Some(CorrectionInstant::At(last)),
            None,
            &TimeZone::UTC,
            last,
        );
        assert_eq!(result.start, Some(canonical_timestamp(Timestamp::MAX)));
        assert_eq!(
            result.problem,
            Some(CorrectionProblem::Rule(
                WorklogCorrectionError::EndBeforeStart
            ))
        );
    }

    #[test]
    fn unchanged_fields_keep_the_original_values() {
        let result = preview(completed(), None, None);
        assert_eq!(
            result,
            CorrectionPreview {
                start: Some(at("2026-11-18T09:00:12.345678Z")),
                end: Some(at("2026-11-18T10:00:00Z")),
                duration_seconds: Some(3587),
                problem: None,
            }
        );
    }

    #[test]
    fn local_fields_resolve_in_the_time_zone() {
        let result = preview_worklog_correction(
            completed(),
            local(" 2026-11-18 ", " 9:30 "),
            local("2026-11-18", "10:45"),
            &TimeZone::get("Europe/Berlin").unwrap(),
            at(NOW),
        );
        assert_eq!(result.start, Some(at("2026-11-18T08:30:00Z")));
        assert_eq!(result.end, Some(at("2026-11-18T09:45:00Z")));
        assert_eq!(result.duration_seconds, Some(4500));
        assert_eq!(result.problem, None);
    }

    #[test]
    fn resolved_instants_are_canonical() {
        let result = preview(
            completed(),
            Some(CorrectionInstant::At(at("2026-11-18T08:00:00.123456789Z"))),
            None,
        );
        assert_eq!(result.start, Some(at("2026-11-18T08:00:00.123456Z")));
    }

    #[test]
    fn unreadable_fields_name_their_side() {
        let result = preview(
            completed(),
            local("2026-11-18", "9.30"),
            local("x", "10:00"),
        );
        assert_eq!(
            result,
            CorrectionPreview {
                start: None,
                end: None,
                duration_seconds: None,
                problem: Some(CorrectionProblem::Start(LocalTimeError::Unreadable)),
            }
        );
        let end = preview(completed(), None, local("2026-11-18", "25:00"));
        assert_eq!(
            end.problem,
            Some(CorrectionProblem::End(LocalTimeError::Unreadable))
        );
        assert_eq!(end.start, Some(at("2026-11-18T09:00:12.345678Z")));
        assert_eq!(end.duration_seconds, None);
    }

    #[test]
    fn a_time_the_clocks_skip_names_no_instant() {
        // Berlin moved its clocks from 02:00 to 03:00 on 29 March 2026.
        let original =
            WorklogTimes::new(at("2026-03-29T05:00:00Z"), Some(at("2026-03-29T06:00:00Z")));
        let result = preview_worklog_correction(
            original,
            local("2026-03-29", "02:30"),
            None,
            &TimeZone::get("Europe/Berlin").unwrap(),
            at(NOW),
        );
        assert_eq!(
            result.problem,
            Some(CorrectionProblem::Start(LocalTimeError::Skipped))
        );
        let end = preview_worklog_correction(
            original,
            None,
            local("2026-03-29", "02:30"),
            &TimeZone::get("Europe/Berlin").unwrap(),
            at(NOW),
        );
        assert_eq!(
            end.problem,
            Some(CorrectionProblem::End(LocalTimeError::Skipped))
        );
    }

    #[test]
    fn a_repeated_time_keeps_the_offset_of_the_time_it_replaces() {
        // Berlin moved its clocks from 03:00 back to 02:00 on 25 October 2026,
        // so 02:00 to 03:00 local happened at 00:00Z to 01:00Z and again at 01:00Z to 02:00Z.
        let berlin = TimeZone::get("Europe/Berlin").unwrap();
        for (replaced, expected) in [
            ("2026-10-25T00:40:00Z", "2026-10-25T00:59:00Z"),
            ("2026-10-25T01:40:00Z", "2026-10-25T01:59:00Z"),
            ("2026-10-24T12:00:00Z", "2026-10-25T00:59:00Z"),
        ] {
            assert_eq!(
                local_minute(&berlin, "2026-10-25", "02:59", at(replaced)),
                Ok(at(expected)),
                "{replaced}"
            );
        }
        // Editing only the end of a worklog in the second 02:00 hour keeps it there.
        let second_hour =
            WorklogTimes::new(at("2026-10-25T01:40:00Z"), Some(at("2026-10-25T01:55:00Z")));
        let result = preview_worklog_correction(
            second_hour,
            None,
            local("2026-10-25", "02:59"),
            &berlin,
            at(NOW),
        );
        assert_eq!(result.end, Some(at("2026-10-25T01:59:00Z")));
        assert_eq!(result.problem, None);
        let start = preview_worklog_correction(
            second_hour,
            local("2026-10-25", "02:30"),
            None,
            &berlin,
            at(NOW),
        );
        assert_eq!(start.start, Some(at("2026-10-25T01:30:00Z")));
    }

    #[test]
    fn the_write_rules_apply_to_the_preview() {
        for (start, end, problem) in [
            ("10:00", "10:00", WorklogCorrectionError::ZeroDuration),
            ("10:00", "09:00", WorklogCorrectionError::EndBeforeStart),
            (
                "12:01",
                "12:30",
                WorklogCorrectionError::StartAfterOccurredAt,
            ),
            ("11:00", "12:01", WorklogCorrectionError::EndAfterOccurredAt),
        ] {
            let result = preview(
                completed(),
                local("2026-11-18", start),
                local("2026-11-18", end),
            );
            assert_eq!(
                result.problem,
                Some(CorrectionProblem::Rule(problem)),
                "{start}-{end}"
            );
        }
        assert_eq!(
            preview(
                completed(),
                local("2026-11-18", "10:00"),
                local("2026-11-18", "09:00")
            )
            .duration_seconds,
            Some(-3600)
        );
        assert_eq!(
            preview(completed(), None, local("2026-11-18", "12:00")).problem,
            None,
            "an end at the current time is allowed"
        );
    }

    #[test]
    fn a_running_worklog_lasts_until_now_and_keeps_running() {
        let running = WorklogTimes::new(at("2026-11-18T09:00:00Z"), None);
        let result = preview(running, local("2026-11-18", "11:00"), None);
        assert_eq!(
            result,
            CorrectionPreview {
                start: Some(at("2026-11-18T11:00:00Z")),
                end: None,
                duration_seconds: Some(3600),
                problem: None,
            }
        );
        assert_eq!(
            preview(running, None, local("2026-11-18", "11:00")).problem,
            Some(CorrectionProblem::Rule(
                WorklogCorrectionError::CompletionStateChanged
            ))
        );
    }

    #[test]
    fn dates_and_times_need_their_exact_shapes() {
        let utc = TimeZone::UTC;
        for (date, time) in [
            ("2026-11-18", "9:30"),
            ("2026-11-18", "09:30"),
            ("2026-02-28", "0:00"),
            ("2026-12-31", "23:59"),
        ] {
            assert!(
                local_minute(&utc, date, time, at(NOW)).is_ok(),
                "{date} {time}"
            );
        }
        for (date, time) in [
            ("2026-11-8", "09:30"),
            ("26-11-18", "09:30"),
            ("+026-11-18", "09:30"),
            ("2026-11-18-01", "09:30"),
            ("2026-02-30", "09:30"),
            ("2026-13-01", "09:30"),
            ("2026/11/18", "09:30"),
            ("2026-11-18", "009:30"),
            ("2026-11-18", "09:3"),
            ("2026-11-18", "09:300"),
            ("2026-11-18", "9"),
            ("2026-11-18", "24:00"),
            ("2026-11-18", "09:60"),
            ("2026-11-18", "+9:30"),
            ("2026-11-18", "09:30:00"),
        ] {
            assert_eq!(
                local_minute(&utc, date, time, at(NOW)),
                Err(LocalTimeError::Unreadable),
                "{date} {time}"
            );
        }
    }

    proptest! {
        /// A dialog fills its fields with the local minute of the stored time,
        /// so saving them unchanged must not move the worklog, not even in an
        /// hour that occurs twice.
        #[test]
        fn the_local_minute_of_an_instant_reads_back_to_it((timezone, at) in local_instants()) {
            let local = timezone.to_datetime(at);
            let read = local_minute(
                &timezone,
                &format_date(local.date()),
                &format!("{:02}:{:02}", local.hour(), local.minute()),
                at,
            );
            let past_minute = SignedDuration::from_secs(local.second().into())
                + SignedDuration::from_nanos(local.subsec_nanosecond().into());
            prop_assert_eq!(read, Ok(at - past_minute));
        }

        #[test]
        fn the_preview_accepts_exactly_the_times_in_order_up_to_now(
            start in 0..100_i64,
            end in prop::option::of(0..100_i64),
            now in 0..100_i64,
        ) {
            let instant = |second| Timestamp::from_second(second).unwrap();
            // A correction keeps whether the worklog is completed.
            let original = WorklogTimes::new(instant(0), end.map(|_| instant(1)));
            let result = preview_worklog_correction(
                original,
                Some(CorrectionInstant::At(instant(start))),
                end.map(|end| CorrectionInstant::At(instant(end))),
                &TimeZone::UTC,
                instant(now),
            );
            let in_order = match end {
                Some(end) => start < end && end <= now,
                None => start <= now,
            };
            prop_assert_eq!(result.problem.is_none(), in_order);
            prop_assert_eq!(result.duration_seconds, Some(end.unwrap_or(now) - start));
        }

        /// Seconds 0 to 599 with neighbors that end or start around the chosen
        /// minute, which begins at second 300.
        #[test]
        fn a_chosen_minute_meets_a_neighbor_only_inside_that_minute(
            spans in prop::collection::vec((0..600_i64, 1..200_i64), 0..4),
            running_from in prop::option::of(0..600_i64),
            second in prop_oneof![3 => Just(0_i64), 1 => 1..60_i64],
        ) {
            let instant = |second| Timestamp::from_second(second).unwrap();
            let chosen = 300 + second;
            let neighbors = spans
                .iter()
                .map(|(start, length)| (*start, Some(start + length)))
                .chain(running_from.map(|start| (start, None)))
                .collect::<Vec<_>>();
            let times = neighbors
                .iter()
                .map(|(start, end)| WorklogTimes::new(instant(*start), end.map(instant)))
                .collect::<Vec<_>>();
            let start = start_after_neighbor(instant(chosen), &times).as_second();
            let end = end_before_neighbor(instant(chosen), &times).as_second();

            let ends = neighbors.iter().filter_map(|(_, end)| *end).collect::<Vec<_>>();
            let starts = neighbors.iter().map(|(start, _)| *start).collect::<Vec<_>>();
            // Only a whole minute stands for all its seconds.
            let shown = chosen..if second == 0 { 360 } else { chosen };
            prop_assert!(start == chosen || (shown.contains(&start) && ends.contains(&start)));
            prop_assert!(end == chosen || (shown.contains(&end) && starts.contains(&end)));
            prop_assert!(!ends.iter().any(|at| shown.contains(at) && *at > start));
            prop_assert!(!starts.iter().any(|at| shown.contains(at) && *at < end));

            // A client reads only the worklogs that overlap the range.
            let (from, to) = neighbor_range(instant(chosen));
            let read = times
                .into_iter()
                .filter(|times| times.start() < to && times.end().is_none_or(|end| end > from))
                .collect::<Vec<_>>();
            prop_assert_eq!(start_after_neighbor(instant(chosen), &read).as_second(), start);
            prop_assert_eq!(end_before_neighbor(instant(chosen), &read).as_second(), end);
        }
    }
}
