//! Calendar periods and timezone boundaries for reports.

use jiff::civil::{Date, DateTime};
use jiff::tz::{AmbiguousOffset, TimeZone};
use jiff::{SignedDuration, Span, Timestamp};

/// Calendar periods available independently of a client's input controls.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum CalendarPreset {
    Today,
    Yesterday,
    Week,
    Month,
    Year,
}

/// Why calendar dates cannot form a report interval.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum CalendarRangeError {
    ReversedDates,
    DatesOutOfRange,
    MissingDay,
    BoundaryOutOfRange,
}

/// Returns inclusive local dates, with weeks starting on Monday.
pub fn preset_dates(preset: CalendarPreset, today: Date) -> Option<(Date, Date)> {
    match preset {
        CalendarPreset::Today => Some((today, today)),
        CalendarPreset::Yesterday => {
            let day = today.yesterday().ok()?;
            Some((day, day))
        }
        CalendarPreset::Week => {
            let from = today
                .checked_sub(Span::new().days(today.weekday().to_monday_zero_offset()))
                .ok()?;
            Some((from, from.checked_add(Span::new().days(6)).ok()?))
        }
        CalendarPreset::Month => month_dates(today),
        CalendarPreset::Year => Some((
            Date::new(today.year(), 1, 1).ok()?,
            Date::new(today.year(), 12, 31).ok()?,
        )),
    }
}

fn month_dates(today: Date) -> Option<(Date, Date)> {
    let from = today.first_of_month();
    Some((
        from,
        from.checked_add(Span::new().months(1))
            .ok()?
            .yesterday()
            .ok()?,
    ))
}

/// Converts inclusive local dates to a UTC interval with an exclusive end.
pub fn inclusive_range(
    timezone: &TimeZone,
    from: Date,
    to: Date,
) -> Result<(Timestamp, Timestamp), CalendarRangeError> {
    if from > to {
        return Err(CalendarRangeError::ReversedDates);
    }
    let next = to
        .tomorrow()
        .map_err(|_| CalendarRangeError::DatesOutOfRange)?;
    Ok((day_start(timezone, from)?, day_start(timezone, next)?))
}

/// Finds the first instant in a local day, choosing the earlier ambiguous time.
///
/// Gaps advance in minutes, then backtrack in seconds to retain historical
/// timezone transitions that did not happen on minute boundaries.
pub(crate) fn day_start(timezone: &TimeZone, date: Date) -> Result<Timestamp, CalendarRangeError> {
    let mut local = date.to_datetime(jiff::civil::Time::midnight());
    loop {
        if local.date() != date {
            return Err(CalendarRangeError::MissingDay);
        }
        match earliest(timezone, local) {
            Err(Skipped) => {
                local = local
                    .checked_add(SignedDuration::from_mins(1))
                    .map_err(|_| CalendarRangeError::BoundaryOutOfRange)?;
            }
            Ok(at) => {
                let mut first = at.ok_or(CalendarRangeError::BoundaryOutOfRange)?;
                for _ in 0..59 {
                    let Ok(previous) = local.checked_sub(SignedDuration::from_secs(1)) else {
                        break;
                    };
                    if previous.date() != date {
                        break;
                    }
                    let Ok(Some(at)) = earliest(timezone, previous) else {
                        break;
                    };
                    local = previous;
                    first = at;
                }
                return Ok(first);
            }
        }
    }
}

/// A local time that the time zone skipped.
struct Skipped;

/// The earlier instant of a local time, `None` when it lies past the
/// supported instants, or `Skipped` when the time zone skipped it.
fn earliest(timezone: &TimeZone, local: DateTime) -> Result<Option<Timestamp>, Skipped> {
    let ambiguous = timezone.to_ambiguous_timestamp(local);
    match ambiguous.offset() {
        AmbiguousOffset::Gap { .. } => Err(Skipped),
        AmbiguousOffset::Unambiguous { .. } | AmbiguousOffset::Fold { .. } => {
            Ok(ambiguous.earlier().ok())
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn date(text: &str) -> Date {
        text.parse().unwrap()
    }

    #[test]
    fn presets_cover_monday_weeks_leap_months_and_date_limits() {
        let today = date("2024-02-29");
        for (preset, from, to) in [
            (CalendarPreset::Today, "2024-02-29", "2024-02-29"),
            (CalendarPreset::Yesterday, "2024-02-28", "2024-02-28"),
            (CalendarPreset::Week, "2024-02-26", "2024-03-03"),
            (CalendarPreset::Month, "2024-02-01", "2024-02-29"),
            (CalendarPreset::Year, "2024-01-01", "2024-12-31"),
        ] {
            assert_eq!(preset_dates(preset, today), Some((date(from), date(to))));
        }
        assert_eq!(preset_dates(CalendarPreset::Yesterday, Date::MIN), None);
        assert_eq!(preset_dates(CalendarPreset::Month, Date::MAX), None);
    }

    #[test]
    fn inclusive_dates_use_the_next_local_midnight_across_dst() {
        for (day, hours) in [("2026-03-29", 23), ("2026-10-25", 25)] {
            let berlin = TimeZone::get("Europe/Berlin").unwrap();
            let (start, end) = inclusive_range(&berlin, date(day), date(day)).unwrap();
            assert_eq!(end.duration_since(start).as_hours(), hours);
            assert_eq!(berlin.to_datetime(start).date(), date(day));
            assert_eq!(
                berlin.to_datetime(end).date(),
                date(day).tomorrow().unwrap()
            );
        }
        assert_eq!(
            inclusive_range(&TimeZone::UTC, date("2026-01-02"), date("2026-01-01")),
            Err(CalendarRangeError::ReversedDates)
        );
        assert_eq!(
            inclusive_range(&TimeZone::UTC, Date::MAX, Date::MAX),
            Err(CalendarRangeError::DatesOutOfRange)
        );
    }

    #[test]
    fn boundaries_cover_skipped_midnights_ambiguity_and_missing_days() {
        for (timezone, day, expected) in [
            ("America/Sao_Paulo", "2018-11-04", "2018-11-04T03:00:00Z"),
            ("America/Havana", "2025-11-02", "2025-11-02T04:00:00Z"),
            ("Africa/Monrovia", "1972-01-07", "1972-01-07T00:44:30Z"),
        ] {
            assert_eq!(
                day_start(&TimeZone::get(timezone).unwrap(), date(day))
                    .unwrap()
                    .to_string(),
                expected
            );
        }
        assert_eq!(
            day_start(&TimeZone::get("Pacific/Apia").unwrap(), date("2011-12-30")),
            Err(CalendarRangeError::MissingDay)
        );
        assert_eq!(
            inclusive_range(
                &TimeZone::get("Pacific/Apia").unwrap(),
                date("2011-12-29"),
                date("2011-12-29")
            ),
            Err(CalendarRangeError::MissingDay)
        );
    }
}
