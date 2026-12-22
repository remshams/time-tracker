use std::time::{Duration, Instant};

use jiff::{SignedDuration, Timestamp};

/// Derives displayed elapsed time from a monotonic clock.
#[derive(Debug, Clone)]
pub(crate) struct ElapsedClock {
    anchor: Instant,
    base: Duration,
}

impl ElapsedClock {
    pub(crate) fn at_anchor(base: Duration, anchor: Instant) -> Self {
        Self { anchor, base }
    }

    pub(crate) fn base_since(start: Timestamp, now: Timestamp) -> Duration {
        Duration::try_from(now.duration_since(start)).unwrap_or(Duration::ZERO)
    }

    fn at(&self, since_anchor: Duration) -> Duration {
        self.base + since_anchor
    }

    pub(crate) fn elapsed_at(&self, now: Instant) -> Duration {
        self.at(now.saturating_duration_since(self.anchor))
    }
}

pub(crate) fn tracking_timestamp(start: Timestamp, elapsed: Duration) -> Timestamp {
    let delta = SignedDuration::try_from(elapsed).unwrap_or(SignedDuration::MAX);
    start.checked_add(delta).ok().unwrap_or(Timestamp::MAX)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn elapsed_clock_and_client_timestamp_share_one_duration() {
        let clock = ElapsedClock::at_anchor(Duration::from_secs(100), Instant::now());
        assert_eq!(clock.at(Duration::from_secs(5)), Duration::from_secs(105));
        let start = Timestamp::from_second(1_767_225_600).unwrap();
        assert_eq!(
            tracking_timestamp(start, Duration::from_secs(5)),
            start + SignedDuration::from_secs(5)
        );
    }

    #[test]
    fn future_clock_anchors_at_zero_and_timestamp_overflow_saturates() {
        let now = Timestamp::now();
        assert_eq!(
            ElapsedClock::base_since(now + SignedDuration::from_secs(1), now),
            Duration::ZERO
        );
        assert_eq!(
            ElapsedClock::base_since(now - SignedDuration::from_secs(5), now),
            Duration::from_secs(5)
        );
        assert_eq!(
            tracking_timestamp(Timestamp::MAX, Duration::MAX),
            Timestamp::MAX
        );
    }
}
