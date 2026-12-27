//! Inputs shared by the property tests of the local-time rules.

use jiff::tz::TimeZone;
use jiff::{SignedDuration, Timestamp};
use proptest::prelude::*;

/// Zones whose clocks do unusual things: Lord Howe moves them by half an hour,
/// Kathmandu is 5:45 ahead of UTC, Apia skipped a whole day, Nuuk skips the
/// hour before midnight, and Sao Paulo, Havana, Beirut and Cairo skipped or
/// repeated midnight.
const TIME_ZONES: [&str; 11] = [
    "UTC",
    "Europe/Berlin",
    "America/New_York",
    "Australia/Lord_Howe",
    "Asia/Kathmandu",
    "Pacific/Apia",
    "America/Nuuk",
    "America/Sao_Paulo",
    "America/Havana",
    "Asia/Beirut",
    "Africa/Cairo",
];

/// The start of 2000. Before it, some zones moved their clocks by other amounts
/// than multiples of half an hour, which the suggested switch times don't
/// follow. No zone has done so since.
const FIRST_SECOND: i64 = 946_684_800;

/// A time zone and an instant from 2000 to 2039, half of them within three
/// hours of a clock change if the zone had one in that time.
pub(crate) fn local_instants() -> impl Strategy<Value = (TimeZone, Timestamp)> {
    let seconds = FIRST_SECOND..2_208_988_800;
    let near_a_change = prop::option::of(-10_800..10_800_i64);
    (
        prop::sample::select(&TIME_ZONES[..]),
        seconds,
        near_a_change,
        0..1_000_000_000_i64,
    )
        .prop_map(|(name, second, near_a_change, nanoseconds)| {
            let timezone = TimeZone::get(name).unwrap();
            let mut at = Timestamp::from_second(second).unwrap();
            if let Some(distance) = near_a_change
                && let Some(change) = timezone.preceding(at).next()
                && change.timestamp().as_second() >= FIRST_SECOND
            {
                at = change.timestamp() + SignedDuration::from_secs(distance);
            }
            (timezone, at + SignedDuration::from_nanos(nanoseconds))
        })
}
