//! Timestamp precision shared by application services and client adapters.

use jiff::Timestamp;
use tracker_domain::{Worklog, WorklogTimes};

/// Discards sub-microsecond digits before validation or comparison.
///
/// This matches persisted UTC timestamps, including instants before the epoch,
/// whose digits are cut toward the earlier instant.
pub fn canonical_timestamp(timestamp: Timestamp) -> Timestamp {
    Timestamp::from_microsecond(timestamp_microseconds(timestamp))
        .expect("the earliest timestamp is a whole second, so cutting digits stays in range")
}

/// Whole microseconds since the epoch, rounded toward the earlier instant.
///
/// jiff rounds toward the epoch, so an instant a nanosecond before the epoch
/// would be microsecond 0 there; chrono, which stored the first rows, made
/// it -1, and storage keeps that.
pub fn timestamp_microseconds(timestamp: Timestamp) -> i64 {
    i64::try_from(timestamp.as_nanosecond().div_euclid(1_000))
        .expect("every timestamp has an i64 microsecond count")
}

/// Normalizes both worklog boundaries without validating their order.
pub fn canonical_worklog_times(times: WorklogTimes) -> WorklogTimes {
    WorklogTimes::new(
        canonical_timestamp(times.start()),
        times.end().map(canonical_timestamp),
    )
}

/// Normalizes a reviewed worklog's boundaries.
///
/// Returns `None` when they lose their positive duration. Stored rows are
/// canonical, so such a reviewed worklog can't match any stored row.
pub fn canonical_worklog(worklog: &Worklog) -> Option<Worklog> {
    let times = canonical_worklog_times(worklog.times());
    Worklog::new(worklog.id(), worklog.task_id(), times.start(), times.end()).ok()
}

#[cfg(test)]
mod tests {
    use super::*;

    fn instant(seconds: i64, nanos: i32) -> Timestamp {
        Timestamp::from_second(seconds).unwrap() + jiff::SignedDuration::from_nanos(nanos.into())
    }

    /// Truncation preserves pre-epoch microseconds and never rounds fractional digits up.
    #[test]
    fn timestamp_truncation_discards_fractional_digits_without_rounding() {
        for seconds in [-1, 0, 100] {
            let input = instant(seconds, 123_456_789);
            let expected = instant(seconds, 123_456_000);
            assert_eq!(canonical_timestamp(input), expected);
            assert_eq!(canonical_timestamp(expected), expected);
        }
        let before_epoch = instant(-1, 999_999_999);
        assert_eq!(canonical_timestamp(before_epoch), instant(-1, 999_999_000));
        assert_eq!(timestamp_microseconds(before_epoch), -1);
        assert_eq!(timestamp_microseconds(instant(-1, 1)), -1_000_000);
        assert_eq!(timestamp_microseconds(instant(0, 1_999)), 1);
    }

    /// The range boundaries normalize without an overflow or panic.
    #[test]
    fn the_extremes_fit_the_canonical_microsecond_range() {
        assert_eq!(canonical_timestamp(Timestamp::MIN), Timestamp::MIN);
        assert_eq!(
            timestamp_microseconds(Timestamp::MIN),
            Timestamp::MIN.as_microsecond()
        );
        assert_eq!(
            canonical_timestamp(Timestamp::MAX),
            Timestamp::MAX - jiff::SignedDuration::from_nanos(999)
        );
        assert_eq!(
            timestamp_microseconds(Timestamp::MAX),
            Timestamp::MAX.as_microsecond()
        );
    }

    /// A reviewed worklog keeps its identity and loses only sub-microsecond digits,
    /// unless that leaves it without a positive duration.
    #[test]
    fn reviewed_worklogs_normalize_or_collapse() {
        let id = tracker_domain::WorklogId::from_uuid(uuid::Uuid::from_u128(1));
        let task_id = tracker_domain::TaskId::from_uuid(uuid::Uuid::from_u128(2));
        let start = Timestamp::new(100, 100).unwrap();
        let worklog =
            Worklog::new(id, task_id, start, Some(Timestamp::new(200, 900).unwrap())).unwrap();
        assert_eq!(
            canonical_worklog(&worklog),
            Some(
                Worklog::new(
                    id,
                    task_id,
                    Timestamp::from_second(100).unwrap(),
                    Some(Timestamp::from_second(200).unwrap()),
                )
                .unwrap()
            )
        );
        let collapsed =
            Worklog::new(id, task_id, start, Some(Timestamp::new(100, 900).unwrap())).unwrap();
        assert_eq!(canonical_worklog(&collapsed), None);
    }

    /// Sub-microsecond differences collapse before order validation, while open ends stay open.
    #[test]
    fn worklog_boundaries_normalize_before_order_validation() {
        let earlier = Timestamp::new(100, 100).unwrap();
        let later = Timestamp::new(100, 900).unwrap();
        let expected = Timestamp::from_second(100).unwrap();
        let completed = canonical_worklog_times(WorklogTimes::new(later, Some(earlier)));
        assert_eq!(completed.start(), expected);
        assert_eq!(completed.end(), Some(expected));
        assert_eq!(
            completed.validate(),
            Err(tracker_domain::WorklogError::ZeroDuration)
        );

        let active = canonical_worklog_times(WorklogTimes::new(later, None));
        assert_eq!(active.start(), expected);
        assert_eq!(active.end(), None);
    }
}
