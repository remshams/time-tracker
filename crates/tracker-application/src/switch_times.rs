//! The times a backdated switch can happen at (ADR 0057).
//!
//! A user who forgot to switch tasks, for example when a meeting started,
//! switches as of an earlier time: the running worklog stops at that time and
//! the chosen task starts there, in one switch write. The time must be after
//! the running worklog's start and not before the end of the chosen task's
//! latest worklog, which the switch write also checks, and not after now, which
//! only these rules check. Clients only offer this while a worklog runs, because while
//! nothing runs the time since the last stop may hold another task's worklog,
//! which a client doesn't see.
//!
//! [`suggest_switch_times`] picks the times a client offers, and
//! [`read_switch_time`] reads a time the user types. Both work in local time,
//! so a client passes its IANA time zone.

use jiff::civil::{Date, Time};
use jiff::tz::{AmbiguousOffset, TimeZone};
use jiff::{SignedDuration, Timestamp};

use crate::timestamps::canonical_timestamp;

/// The most suggestions a client shows.
const SUGGESTION_LIMIT: usize = 5;

/// The interval whose marks stand in when no mark on the chosen interval fits.
pub const FALLBACK_INTERVAL: SwitchTimeInterval = SwitchTimeInterval::Five;

/// How long ago a typed clock time can lie on the previous day. That only
/// happens in the first six hours after midnight. A typing error later in the
/// day stays a time that is still ahead.
const PREVIOUS_DAY_LIMIT: SignedDuration = SignedDuration::from_hours(6);

/// How far apart suggested switch times are. Suggestions sit on multiples of
/// it within the local hour, such as :00, :15, :30 and :45.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum SwitchTimeInterval {
    Five,
    Ten,
    Fifteen,
    Thirty,
}

impl SwitchTimeInterval {
    /// The interval of `minutes`, or `None` unless it is 5, 10, 15 or 30.
    pub fn from_minutes(minutes: u32) -> Option<Self> {
        match minutes {
            5 => Some(Self::Five),
            10 => Some(Self::Ten),
            15 => Some(Self::Fifteen),
            30 => Some(Self::Thirty),
            _ => None,
        }
    }

    pub fn minutes(self) -> u32 {
        match self {
            Self::Five => 5,
            Self::Ten => 10,
            Self::Fifteen => 15,
            Self::Thirty => 30,
        }
    }
}

/// The times a client offers for a backdated switch.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SwitchTimeSuggestions {
    /// Oldest first, so they read like a timeline. Empty when the running
    /// worklog started, or the chosen task's latest one ended, after the newest
    /// five-minute mark.
    pub times: Vec<Timestamp>,
    /// The index of the suggestion to preselect, or `None` without suggestions.
    pub preselected: Option<usize>,
}

/// Why a typed switch time can't be used.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum SwitchTimeProblem {
    /// The text is no time this module reads.
    Unreadable,
    /// The clocks skipped this time today, for example 02:30 when daylight
    /// saving time starts at 02:00.
    Skipped,
    /// The time is after now.
    InFuture,
    /// The time isn't after the running worklog's start.
    NotAfterStart,
    /// The time is before the end of the chosen task's latest worklog. The new
    /// worklog has no end, so it would overlap that one.
    OverlapsTask { task_end: Timestamp },
}

/// The two worklogs that limit how early a switch can happen.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct SwitchTimeLimits {
    running_start: Timestamp,
    task_end: Option<Timestamp>,
}

impl SwitchTimeLimits {
    /// `running_start` is the running worklog's start, and `task_end` the end
    /// of the chosen task's latest worklog, or `None` when the task has none or
    /// the client doesn't know it. Then only the switch write finds an overlap.
    pub fn new(running_start: Timestamp, task_end: Option<Timestamp>) -> Self {
        Self {
            running_start: canonical_timestamp(running_start),
            task_end: task_end.map(canonical_timestamp),
        }
    }

    fn check(self, time: Timestamp) -> Result<Timestamp, SwitchTimeProblem> {
        if time <= self.running_start {
            Err(SwitchTimeProblem::NotAfterStart)
        } else if let Some(task_end) = self.task_end.filter(|end| time < *end) {
            Err(SwitchTimeProblem::OverlapsTask { task_end })
        } else {
            Ok(time)
        }
    }
}

/// The newest marks every `interval` within `limits`, up to
/// [`SUGGESTION_LIMIT`] of them and none after `now`, oldest first. When no
/// mark on `interval` fits, the newest five-minute marks.
///
/// The preselected suggestion is the newest full or half hour, because
/// meetings start there, or else the newest suggestion.
pub fn suggest_switch_times(
    limits: SwitchTimeLimits,
    now: Timestamp,
    timezone: &TimeZone,
    interval: SwitchTimeInterval,
) -> SwitchTimeSuggestions {
    let now = canonical_timestamp(now);
    let mut times = marks(limits, now, timezone, interval);
    if times.is_empty() {
        times = marks(limits, now, timezone, FALLBACK_INTERVAL);
    }
    times.reverse();
    let preselected = times
        .iter()
        .rposition(|time| timezone.to_datetime(*time).minute() % 30 == 0)
        .or(times.len().checked_sub(1));
    SwitchTimeSuggestions { times, preselected }
}

/// Reads a typed switch time and checks it against `limits`.
///
/// Reads `9:45`, `9.45`, `945` and `9` as that local time today, and `-15`
/// and `15m` as that many minutes before `now`. A local time that is still
/// ahead today is yesterday's when that was at most six hours ago, so `23:50`
/// works just after midnight. Surrounding spaces and case are ignored. A local time that occurs twice, when the clocks go back, is
/// the later occurrence unless that one is still ahead. Problems come in this
/// order: unreadable, skipped, in the future, not after the start, overlapping
/// the chosen task.
pub fn read_switch_time(
    text: &str,
    limits: SwitchTimeLimits,
    now: Timestamp,
    timezone: &TimeZone,
) -> Result<Timestamp, SwitchTimeProblem> {
    let now = canonical_timestamp(now);
    let text = text.trim().to_ascii_lowercase();
    let time = if let Some(minutes) = text.strip_prefix('-').or(text.strip_suffix('m')) {
        minutes_ago(minutes, now)?
    } else {
        clock_time(&text, now, timezone)?
    };
    if time > now {
        Err(SwitchTimeProblem::InFuture)
    } else {
        limits.check(time)
    }
}

/// The marks every `interval` in local time, newest first: from the newest one
/// not after `now`, back to the oldest one within `limits`.
fn marks(
    limits: SwitchTimeLimits,
    now: Timestamp,
    timezone: &TimeZone,
    interval: SwitchTimeInterval,
) -> Vec<Timestamp> {
    let step = SignedDuration::from_mins(i64::from(interval.minutes()));
    let local = timezone.to_datetime(now);
    let past_mark =
        SignedDuration::from_mins(i64::from(local.minute() as u32 % interval.minutes()))
            + SignedDuration::from_secs(i64::from(local.second()))
            + SignedDuration::from_nanos(i64::from(local.subsec_nanosecond()));
    let mut found = Vec::new();
    let mut mark = now.checked_sub(past_mark).ok();
    while let Some(time) = mark.filter(|time| limits.check(*time).is_ok()) {
        if found.len() == SUGGESTION_LIMIT {
            break;
        }
        found.push(time);
        mark = time.checked_sub(step).ok();
    }
    found
}

/// `-15` or `15m` without the sign or the unit: a positive number of minutes.
fn minutes_ago(digits: &str, now: Timestamp) -> Result<Timestamp, SwitchTimeProblem> {
    let minutes = number(digits, 1..=6)
        .filter(|minutes| *minutes > 0)
        .ok_or(SwitchTimeProblem::Unreadable)?;
    // Only instants near the earliest supported one, which a client never
    // sends, leave nothing to subtract from.
    now.checked_sub(SignedDuration::from_mins(i64::from(minutes)))
        .map_err(|_| SwitchTimeProblem::Unreadable)
}

/// `9:45`, `9.45`, `945` or `9`, as that local time today, or yesterday when
/// it is still ahead today and was at most [`PREVIOUS_DAY_LIMIT`] ago.
fn clock_time(
    text: &str,
    now: Timestamp,
    timezone: &TimeZone,
) -> Result<Timestamp, SwitchTimeProblem> {
    let (hour, minute) = match text.split_once([':', '.']) {
        Some((hour, minute)) => (number(hour, 1..=2), number(minute, 2..=2)),
        None => {
            let digits = number(text, 1..=4);
            if text.len() <= 2 {
                (digits, Some(0))
            } else {
                (
                    digits.map(|value| value / 100),
                    digits.map(|value| value % 100),
                )
            }
        }
    };
    let time = hour
        .zip(minute)
        .and_then(|(hour, minute)| {
            Time::new(hour.try_into().ok()?, minute.try_into().ok()?, 0, 0).ok()
        })
        .ok_or(SwitchTimeProblem::Unreadable)?;
    let on_the_date_of = |instant: Timestamp| {
        let date = timezone.to_datetime(instant).date();
        on_date(date, time, now, timezone)
    };
    let today = on_the_date_of(now)?;
    if today <= now {
        return Ok(today);
    }
    let earlier = now
        .checked_sub(PREVIOUS_DAY_LIMIT)
        .ok()
        .and_then(|limit| on_the_date_of(limit).ok().filter(|time| *time >= limit));
    Ok(earlier.unwrap_or(today))
}

/// The local `time` on `date`. When it occurs twice, the later occurrence
/// unless that one is after `now`.
fn on_date(
    date: Date,
    time: Time,
    now: Timestamp,
    timezone: &TimeZone,
) -> Result<Timestamp, SwitchTimeProblem> {
    let ambiguous = timezone.to_ambiguous_timestamp(date.to_datetime(time));
    // A time past the supported instants has no instant either, as chrono
    // reported it; only a `now` near the limits, which a client never sends,
    // gets there.
    let instant =
        |result: Result<Timestamp, jiff::Error>| result.map_err(|_| SwitchTimeProblem::Skipped);
    match ambiguous.offset() {
        AmbiguousOffset::Unambiguous { .. } => instant(ambiguous.compatible()),
        AmbiguousOffset::Fold { .. } => {
            let second = instant(ambiguous.later())?;
            if second <= now {
                Ok(second)
            } else {
                instant(ambiguous.earlier())
            }
        }
        AmbiguousOffset::Gap { .. } => Err(SwitchTimeProblem::Skipped),
    }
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

    use super::*;
    use crate::test_support::local_instants;

    fn berlin() -> TimeZone {
        TimeZone::get("Europe/Berlin").unwrap()
    }

    fn at(text: &str) -> Timestamp {
        text.parse().unwrap()
    }

    fn times(texts: &[&str]) -> Vec<Timestamp> {
        texts.iter().map(|text| at(text)).collect()
    }

    // 16:42:30 in &berlin().
    const NOW: &str = "2026-11-18T15:42:30.5Z";

    /// The limits of a switch to a task without worklogs.
    fn since(start: Timestamp) -> SwitchTimeLimits {
        SwitchTimeLimits::new(start, None)
    }

    fn suggest(start: &str, interval: SwitchTimeInterval) -> SwitchTimeSuggestions {
        suggest_switch_times(since(at(start)), at(NOW), &berlin(), interval)
    }

    fn read(text: &str) -> Result<Timestamp, SwitchTimeProblem> {
        // The running worklog started at 09:00 in &berlin().
        read_switch_time(text, since(at("2026-11-18T08:00:00Z")), at(NOW), &berlin())
    }

    #[test]
    fn the_interval_accepts_only_its_four_lengths() {
        for minutes in [5, 10, 15, 30] {
            assert_eq!(
                SwitchTimeInterval::from_minutes(minutes).map(SwitchTimeInterval::minutes),
                Some(minutes)
            );
        }
        for minutes in [0, 1, 20, 45, 60] {
            assert_eq!(SwitchTimeInterval::from_minutes(minutes), None, "{minutes}");
        }
    }

    #[test]
    fn suggestions_are_the_newest_local_marks_oldest_first() {
        let result = suggest("2026-11-18T08:00:00Z", SwitchTimeInterval::Fifteen);
        assert_eq!(
            result.times,
            times(&[
                "2026-11-18T14:30:00Z",
                "2026-11-18T14:45:00Z",
                "2026-11-18T15:00:00Z",
                "2026-11-18T15:15:00Z",
                "2026-11-18T15:30:00Z",
            ])
        );
        assert_eq!(result.preselected, Some(4), "16:30 is the newest half hour");
    }

    #[test]
    fn suggestions_stay_after_the_running_start() {
        let result = suggest("2026-11-18T15:00:00Z", SwitchTimeInterval::Fifteen);
        assert_eq!(
            result.times,
            times(&["2026-11-18T15:15:00Z", "2026-11-18T15:30:00Z"]),
            "16:00 is the start itself, so it isn't after it"
        );
        assert_eq!(result.preselected, Some(1));
    }

    #[test]
    fn five_minute_marks_stand_in_and_the_newest_is_preselected_without_a_half_hour() {
        // Thirty has no mark after 16:31, so its five-minute fallback matches Five.
        for interval in [SwitchTimeInterval::Five, SwitchTimeInterval::Thirty] {
            let result = suggest("2026-11-18T15:31:00Z", interval);
            assert_eq!(
                result.times,
                times(&["2026-11-18T15:35:00Z", "2026-11-18T15:40:00Z"]),
                "{interval:?}"
            );
            assert_eq!(result.preselected, Some(1), "{interval:?}");
        }
    }

    #[test]
    fn a_worklog_younger_than_the_newest_five_minute_mark_has_no_suggestions() {
        assert_eq!(
            suggest("2026-11-18T15:40:00Z", SwitchTimeInterval::Fifteen),
            SwitchTimeSuggestions {
                times: Vec::new(),
                preselected: None,
            }
        );
    }

    #[test]
    fn a_mark_at_now_itself_is_suggested() {
        let result = suggest_switch_times(
            since(at("2026-11-18T15:20:00Z")),
            at("2026-11-18T15:30:00Z"),
            &berlin(),
            SwitchTimeInterval::Fifteen,
        );
        assert_eq!(result.times, times(&["2026-11-18T15:30:00Z"]));
    }

    #[test]
    fn marks_follow_the_local_hour_in_a_zone_with_a_quarter_hour_offset() {
        // Nepal is 5:45 ahead of UTC, so it is 21:27 there, and local 21:00 is 15:15Z.
        let result = suggest_switch_times(
            since(at("2026-11-18T14:00:00Z")),
            at(NOW),
            &TimeZone::get("Asia/Kathmandu").unwrap(),
            SwitchTimeInterval::Fifteen,
        );
        assert_eq!(
            result.times,
            times(&[
                "2026-11-18T14:30:00Z",
                "2026-11-18T14:45:00Z",
                "2026-11-18T15:00:00Z",
                "2026-11-18T15:15:00Z",
                "2026-11-18T15:30:00Z",
            ])
        );
        assert_eq!(result.preselected, Some(3), "21:00 local is a full hour");
    }

    #[test]
    fn suggestions_cross_the_hour_when_the_clocks_go_back() {
        // &berlin() moved its clocks from 03:00 back to 02:00 on 25 October 2026 at 01:00Z.
        let result = suggest_switch_times(
            since(at("2026-10-24T22:00:00Z")),
            at("2026-10-25T01:20:00Z"),
            &berlin(),
            SwitchTimeInterval::Thirty,
        );
        assert_eq!(
            result.times,
            times(&[
                "2026-10-24T23:00:00Z",
                "2026-10-24T23:30:00Z",
                "2026-10-25T00:00:00Z",
                "2026-10-25T00:30:00Z",
                "2026-10-25T01:00:00Z",
            ])
        );
    }

    #[test]
    fn typed_clock_times_are_today_in_the_time_zone() {
        for text in ["9:45", " 09:45 ", "9.45", "945", "0945"] {
            assert_eq!(read(text), Ok(at("2026-11-18T08:45:00Z")), "{text:?}");
        }
        for text in ["16", "16:00", "1600"] {
            assert_eq!(read(text), Ok(at("2026-11-18T15:00:00Z")), "{text:?}");
        }
    }

    #[test]
    fn typed_minutes_count_back_from_now() {
        for text in ["-15", "15m", " 15M "] {
            assert_eq!(read(text), Ok(at("2026-11-18T15:27:30.5Z")), "{text:?}");
        }
    }

    #[test]
    fn unreadable_text_is_a_problem() {
        for text in [
            "", "soon", "-0", "0m", "-", "m", "-+5", "--5", "-1234567", "9:5", "9:456", "123:00",
            "24", "24:00", "9:60", "12345", "+945", "9h", "9:45pm", "٩:٤٥",
        ] {
            assert_eq!(read(text), Err(SwitchTimeProblem::Unreadable), "{text:?}");
        }
    }

    #[test]
    fn minutes_before_the_earliest_date_are_unreadable() {
        let now = Timestamp::MIN + SignedDuration::from_secs(30);
        assert_eq!(
            read_switch_time("-1", since(Timestamp::MIN), now, &TimeZone::UTC),
            Err(SwitchTimeProblem::Unreadable)
        );
    }

    #[test]
    fn a_time_after_now_is_still_ahead() {
        assert_eq!(read("16:43"), Err(SwitchTimeProblem::InFuture));
        assert_eq!(read("23"), Err(SwitchTimeProblem::InFuture));
        assert_eq!(
            read("16:42"),
            Ok(at("2026-11-18T15:42:00Z")),
            "the current minute has begun"
        );
    }

    #[test]
    fn a_time_still_ahead_today_is_yesterdays_up_to_six_hours_ago() {
        // The running worklog started at 17:00 in Berlin on 17 November.
        let read_at = |text: &str, now: &str| {
            read_switch_time(text, since(at("2026-11-17T16:00:00Z")), at(now), &berlin())
        };
        let yesterday = Ok(at("2026-11-17T22:50:00Z"));
        assert_eq!(read_at("23:50", "2026-11-17T23:10:00Z"), yesterday, "00:10");
        assert_eq!(read_at("23:50", "2026-11-18T04:50:00Z"), yesterday, "05:50");
        assert_eq!(
            read_at("23:50", "2026-11-18T04:51:00Z"),
            Err(SwitchTimeProblem::InFuture),
            "05:51"
        );
        assert_eq!(
            read_at("16:59", "2026-11-17T21:00:00Z"),
            Err(SwitchTimeProblem::NotAfterStart),
            "a time that passed today stays today"
        );
    }

    #[test]
    fn yesterdays_time_is_checked_against_the_running_start() {
        // 00:10 in Berlin, and the running worklog started at 23:55.
        assert_eq!(
            read_switch_time(
                "23:50",
                since(at("2026-11-17T22:55:00Z")),
                at("2026-11-17T23:10:00Z"),
                &berlin()
            ),
            Err(SwitchTimeProblem::NotAfterStart)
        );
    }

    #[test]
    fn a_time_not_after_the_running_start_is_refused() {
        assert_eq!(read("9:00"), Err(SwitchTimeProblem::NotAfterStart));
        assert_eq!(read("8"), Err(SwitchTimeProblem::NotAfterStart));
        assert_eq!(read("-1000"), Err(SwitchTimeProblem::NotAfterStart));
        assert_eq!(read("9:01"), Ok(at("2026-11-18T08:01:00Z")));
    }

    #[test]
    fn a_time_before_the_end_of_the_chosen_tasks_latest_worklog_is_refused() {
        // The running worklog started at 09:00 in Berlin, the task's latest one ended at 16:15.
        let task_end = at("2026-11-18T15:15:00Z");
        let limits = SwitchTimeLimits::new(at("2026-11-18T08:00:00Z"), Some(task_end));
        let read = |text: &str| read_switch_time(text, limits, at(NOW), &berlin());
        assert_eq!(
            read("16:14"),
            Err(SwitchTimeProblem::OverlapsTask { task_end })
        );
        assert_eq!(read("16:15"), Ok(task_end));
        assert_eq!(read("9:00"), Err(SwitchTimeProblem::NotAfterStart));
        assert_eq!(
            suggest_switch_times(limits, at(NOW), &berlin(), SwitchTimeInterval::Fifteen).times,
            times(&["2026-11-18T15:15:00Z", "2026-11-18T15:30:00Z"])
        );
    }

    #[test]
    fn the_checks_compare_canonical_instants() {
        let start = at("2026-11-18T08:00:00.0000009Z");
        assert_eq!(
            read_switch_time("9:00", since(start), at(NOW), &berlin()),
            Err(SwitchTimeProblem::NotAfterStart),
            "the start loses its sub-microsecond digits, as stored"
        );
        let task_end = SwitchTimeLimits::new(at("2026-11-18T07:00:00Z"), Some(start));
        assert_eq!(
            read_switch_time("9:00", task_end, at(NOW), &berlin()),
            Ok(at("2026-11-18T08:00:00Z")),
            "so does the task's end"
        );
        let now = at("2026-11-18T15:42:00.0000009Z");
        assert_eq!(
            read_switch_time("16:42", since(at("2026-11-18T08:00:00Z")), now, &berlin()),
            Ok(at("2026-11-18T15:42:00Z"))
        );
        assert_eq!(
            read_switch_time("-1", since(at("2026-11-18T08:00:00Z")), now, &berlin()),
            Ok(at("2026-11-18T15:41:00Z")),
            "minutes count back from the canonical now"
        );
        let suggestions = suggest_switch_times(
            since(at("2026-11-18T15:29:59.9999999Z")),
            at("2026-11-18T15:30:00.0000009Z"),
            &berlin(),
            SwitchTimeInterval::Fifteen,
        );
        assert_eq!(suggestions.times, times(&["2026-11-18T15:30:00Z"]));
    }

    #[test]
    fn a_time_the_clocks_skip_is_a_problem() {
        // &berlin() moved its clocks from 02:00 to 03:00 on 29 March 2026.
        assert_eq!(
            read_switch_time(
                "2:30",
                since(at("2026-03-28T20:00:00Z")),
                at("2026-03-29T05:00:00Z"),
                &berlin()
            ),
            Err(SwitchTimeProblem::Skipped)
        );
    }

    #[test]
    fn a_repeated_time_is_the_later_occurrence_unless_that_is_still_ahead() {
        // &berlin() repeated 02:00 to 03:00 local on 25 October 2026: at 00:00Z to 01:00Z and at 01:00Z to 02:00Z.
        let start = at("2026-10-24T20:00:00Z");
        assert_eq!(
            read_switch_time("2:30", since(start), at("2026-10-25T05:00:00Z"), &berlin()),
            Ok(at("2026-10-25T01:30:00Z"))
        );
        assert_eq!(
            read_switch_time("2:30", since(start), at("2026-10-25T01:10:00Z"), &berlin()),
            Ok(at("2026-10-25T00:30:00Z"))
        );
    }

    /// The newest [`SUGGESTION_LIMIT`] whole minutes after `start`, not before
    /// `task_end` and not after `now` whose local minute is a multiple of `interval`, oldest
    /// first, found by looking at every minute.
    fn newest_minutes_on(
        interval: i8,
        start: Timestamp,
        task_end: Timestamp,
        now: Timestamp,
        timezone: &TimeZone,
    ) -> Vec<Timestamp> {
        let on_a_mark: Vec<_> = (start.as_second() / 60..=now.as_second() / 60)
            .map(|minute| Timestamp::from_second(minute * 60).unwrap())
            .filter(|time| canonical_timestamp(start) < *time && *time <= now)
            .filter(|time| canonical_timestamp(task_end) <= *time)
            .filter(|time| timezone.to_datetime(*time).minute() % interval == 0)
            .collect();
        on_a_mark[on_a_mark.len().saturating_sub(SUGGESTION_LIMIT)..].to_vec()
    }

    proptest! {
        #[test]
        fn suggestions_are_the_newest_minutes_on_a_mark(
            (timezone, now) in local_instants(),
            seconds in 0..20_000_i64,
            seconds_since_the_task in 0..20_000_i64,
            interval in prop::sample::select(vec![
                SwitchTimeInterval::Five,
                SwitchTimeInterval::Ten,
                SwitchTimeInterval::Fifteen,
                SwitchTimeInterval::Thirty,
            ]),
        ) {
            let start = now - SignedDuration::from_secs(seconds);
            let task_end = now - SignedDuration::from_secs(seconds_since_the_task);
            let mut expected =
                newest_minutes_on(interval.minutes() as i8, start, task_end, now, &timezone);
            if expected.is_empty() {
                expected = newest_minutes_on(5, start, task_end, now, &timezone);
            }
            let limits = SwitchTimeLimits::new(start, Some(task_end));
            let result = suggest_switch_times(limits, now, &timezone, interval);
            prop_assert_eq!(&result.times, &expected);
            prop_assert_eq!(result.preselected.is_some(), !expected.is_empty());
            if let Some(index) = result.preselected {
                let half_hour = |time: &Timestamp| timezone.to_datetime(*time).minute() % 30 == 0;
                prop_assert!(!expected[index + 1..].iter().any(half_hour));
                prop_assert!(half_hour(&expected[index]) || !expected.iter().any(half_hour));
            }
        }

        #[test]
        fn a_typed_time_is_within_the_limits_and_not_after_now(
            (timezone, now) in local_instants(),
            seconds in 0..100_000_i64,
            seconds_since_the_task in 0..100_000_i64,
            text in "-?[0-9]{1,4}([:.][0-9]{2})?m?",
        ) {
            let start = now - SignedDuration::from_secs(seconds);
            let task_end = now - SignedDuration::from_secs(seconds_since_the_task);
            let limits = SwitchTimeLimits::new(start, Some(task_end));
            if let Ok(time) = read_switch_time(&text, limits, now, &timezone) {
                prop_assert!(canonical_timestamp(start) < time && time <= now);
                prop_assert!(canonical_timestamp(task_end) <= time);
            }
        }

        #[test]
        fn a_time_on_another_day_is_at_most_six_hours_ago(
            (timezone, now) in local_instants(),
            (hour, minute) in (0..24, 0..60),
        ) {
            let start = now - SignedDuration::from_hours(72);
            let text = format!("{hour}:{minute:02}");
            if let Ok(time) = read_switch_time(&text, since(start), now, &timezone)
                && timezone.to_datetime(time).date() != timezone.to_datetime(now).date()
            {
                prop_assert!(now.duration_since(time) <= SignedDuration::from_hours(6));
            }
        }

        #[test]
        fn every_minute_that_passed_today_or_up_to_six_hours_ago_can_be_typed(
            (timezone, now) in local_instants(),
            minutes in 0..600_i64,
        ) {
            let passed = timezone.to_datetime(now - SignedDuration::from_mins(minutes));
            // `prop_assume!` would abort long runs here, because it allows only
            // 1,024 rejected inputs.
            if minutes < 360 || passed.date() == timezone.to_datetime(now).date() {
                let start = now - SignedDuration::from_hours(48);
                let text = format!("{}:{:02}", passed.hour(), passed.minute());
                let read = read_switch_time(&text, since(start), now, &timezone).unwrap();
                let expected = passed.date().at(passed.hour(), passed.minute(), 0, 0);
                prop_assert_eq!(timezone.to_datetime(read), expected);
            }
        }
    }
}
