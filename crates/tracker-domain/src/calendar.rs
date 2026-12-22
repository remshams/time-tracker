//! The text form of calendar dates.
//!
//! The text stays as chrono wrote and read it before the switch to jiff
//! (ADR 0061), because note keys, wire values and screens show it: four year
//! digits for years 0 to 9999, and a sign before an earlier year, such as
//! `-0001`. jiff's own form for such a year has six digits. Time zone names
//! match their letter case, as chrono-tz's did.

use std::fmt;

use jiff::civil::Date;
use jiff::tz::TimeZone;

/// Writes `date` as `YYYY-MM-DD`, with a sign before a year before 0.
pub fn format_date(date: Date) -> String {
    let year = date.year();
    let year = if year >= 0 {
        format!("{year:04}")
    } else {
        format!("{year:+05}")
    };
    format!("{year}-{:02}-{:02}", date.month(), date.day())
}

/// Reads a date as chrono's `%Y-%m-%d` format read it.
///
/// Whitespace may precede each number. The month and day have one or two
/// digits, a year without a sign one to four, and a year with a sign any
/// number. The result must be a real date.
pub fn parse_date(text: &str) -> Option<Date> {
    read(text, Spacing::BeforeNumbers).ok()
}

/// Reads a date as chrono's `NaiveDate::from_str` read it: like
/// [`parse_date`], and whitespace may also follow each number. The error
/// names what is wrong in chrono's words.
pub fn read_date(text: &str) -> Result<Date, DateTextError> {
    read(text, Spacing::AroundNumbers)
}

/// Why text is no date. The messages are chrono's.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum DateTextError {
    /// A field is outside its range, the date doesn't exist, or the year
    /// lies outside -9999 to 9999.
    OutOfRange,
    /// A character is not where the format allows it.
    Invalid,
    /// The text ends before the date does.
    TooShort,
    /// Text follows the date.
    TooLong,
}

impl fmt::Display for DateTextError {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        formatter.write_str(match self {
            Self::OutOfRange => "input is out of range",
            Self::Invalid => "input contains invalid characters",
            Self::TooShort => "premature end of input",
            Self::TooLong => "trailing input",
        })
    }
}

impl std::error::Error for DateTextError {}

/// Where whitespace may stand.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Spacing {
    BeforeNumbers,
    AroundNumbers,
}

fn read(text: &str, spacing: Spacing) -> Result<Date, DateTextError> {
    let mut rest = text;
    let field = |rest: &mut &str, width: Option<usize>, range: std::ops::RangeInclusive<i64>| {
        let value = number(rest, width)?;
        if spacing == Spacing::AroundNumbers {
            *rest = rest.trim_start();
        }
        if range.contains(&value) {
            Ok(value)
        } else {
            Err(DateTextError::OutOfRange)
        }
    };
    let year = field(&mut rest, None, i64::from(i32::MIN)..=i64::from(i32::MAX))?;
    hyphen(&mut rest)?;
    let month = field(&mut rest, Some(2), 1..=12)?;
    hyphen(&mut rest)?;
    let day = field(&mut rest, Some(2), 1..=31)?;
    if !rest.is_empty() {
        return Err(DateTextError::TooLong);
    }
    let year = i16::try_from(year).map_err(|_| DateTextError::OutOfRange)?;
    // The month and day are in range, so they fit.
    Date::new(year, month as i8, day as i8).map_err(|_| DateTextError::OutOfRange)
}

/// A number after optional whitespace. `width` limits the digits of a
/// number without a sign; `None` marks the year, which may have a sign and
/// then any number of digits, and otherwise four.
fn number(rest: &mut &str, width: Option<usize>) -> Result<i64, DateTextError> {
    *rest = rest.trim_start();
    let (negative, longest) = match (width, rest.as_bytes().first()) {
        (None, Some(b'-')) => (true, usize::MAX),
        (None, Some(b'+')) => (false, usize::MAX),
        (None, _) => return digits(rest, 4),
        (Some(width), _) => return digits(rest, width),
    };
    *rest = &rest[1..];
    let magnitude = digits(rest, longest)?;
    Ok(if negative { -magnitude } else { magnitude })
}

/// At least one and at most `longest` ASCII digits.
fn digits(rest: &mut &str, longest: usize) -> Result<i64, DateTextError> {
    let count = rest
        .bytes()
        .take(longest)
        .take_while(u8::is_ascii_digit)
        .count();
    if count == 0 {
        return Err(if rest.is_empty() {
            DateTextError::TooShort
        } else {
            DateTextError::Invalid
        });
    }
    // Only ASCII digits, so parsing can fail only on overflow.
    let value = rest[..count]
        .parse::<i64>()
        .map_err(|_| DateTextError::OutOfRange)?;
    *rest = &rest[count..];
    Ok(value)
}

fn hyphen(rest: &mut &str) -> Result<(), DateTextError> {
    match rest.strip_prefix('-') {
        Some(after) => {
            *rest = after;
            Ok(())
        }
        None if rest.is_empty() => Err(DateTextError::TooShort),
        None => Err(DateTextError::Invalid),
    }
}

/// The IANA time zone called exactly `name`, such as `Europe/Berlin`.
///
/// jiff ignores letter case and also knows `Factory` and `posixrules`;
/// chrono-tz knew neither and required the exact case, so this does too.
pub fn time_zone(name: &str) -> Option<TimeZone> {
    if matches!(name, "Factory" | "posixrules") {
        return None;
    }
    TimeZone::get(name)
        .ok()
        .filter(|zone| zone.iana_name() == Some(name))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn dates_show_four_year_digits_and_a_sign_before_year_zero() {
        for (year, text) in [
            (2026, "2026-03-04"),
            (26, "0026-03-04"),
            (0, "0000-03-04"),
            (-1, "-0001-03-04"),
            (-9999, "-9999-03-04"),
            (9999, "9999-03-04"),
        ] {
            assert_eq!(format_date(Date::new(year, 3, 4).unwrap()), text);
        }
    }

    #[test]
    fn dates_read_short_fields_and_signed_years() {
        for (text, expected) in [
            ("2026-03-04", (2026, 3, 4)),
            ("2026-3-4", (2026, 3, 4)),
            ("26-03-04", (26, 3, 4)),
            ("0-03-04", (0, 3, 4)),
            ("+2026-03-04", (2026, 3, 4)),
            ("+002026-03-04", (2026, 3, 4)),
            ("-0001-03-04", (-1, 3, 4)),
            ("-1-03-04", (-1, 3, 4)),
            (" 2026-03-04", (2026, 3, 4)),
            ("2026- 3-\t04", (2026, 3, 4)),
            ("\u{3000}2026-03-04", (2026, 3, 4)),
        ] {
            let (year, month, day) = expected;
            assert_eq!(
                parse_date(text),
                Some(Date::new(year, month, day).unwrap()),
                "{text}"
            );
        }
    }

    #[test]
    fn time_zones_match_their_name_exactly() {
        for name in [
            "UTC",
            "Etc/UTC",
            "Europe/Berlin",
            "US/Eastern",
            "Asia/Tokyo",
        ] {
            assert_eq!(
                time_zone(name).and_then(|zone| zone.iana_name().map(str::to_owned)),
                Some(name.to_owned()),
                "{name}"
            );
        }
        for name in [
            "utc",
            "europe/berlin",
            "EUROPE/BERLIN",
            "Factory",
            "posixrules",
            "Mars/Olympus",
            "",
            " UTC",
        ] {
            assert!(time_zone(name).is_none(), "{name:?}");
        }
    }

    #[test]
    fn read_dates_also_allow_whitespace_after_each_number() {
        for text in [
            "2026 - 01 - 02",
            " 2026-01-02",
            "2026-01-02 ",
            "2026\t-01-02\u{a0}",
        ] {
            assert_eq!(
                read_date(text),
                Ok(Date::new(2026, 1, 2).unwrap()),
                "{text:?}"
            );
        }
    }

    #[test]
    fn read_dates_name_what_is_wrong_in_chronos_words() {
        for (text, error) in [
            ("", DateTextError::TooShort),
            (" ", DateTextError::TooShort),
            ("2026-01", DateTextError::TooShort),
            ("2026-01-", DateTextError::TooShort),
            ("-", DateTextError::TooShort),
            ("x", DateTextError::Invalid),
            ("2026/01/02", DateTextError::Invalid),
            ("2026-x-02", DateTextError::Invalid),
            ("02026-01-02", DateTextError::Invalid),
            ("2026-01-02x", DateTextError::TooLong),
            ("2026-01-023", DateTextError::TooLong),
            ("2026-02-30", DateTextError::OutOfRange),
            ("2026-13-01", DateTextError::OutOfRange),
            ("2026-00-01", DateTextError::OutOfRange),
            ("2026-01-32", DateTextError::OutOfRange),
            ("2026-003-01", DateTextError::OutOfRange),
            ("+10000-01-01", DateTextError::OutOfRange),
            ("-10000-01-01", DateTextError::OutOfRange),
            ("+2147483648-01-01", DateTextError::OutOfRange),
            ("+2147483648x", DateTextError::OutOfRange),
            ("-2147483649x", DateTextError::OutOfRange),
            ("99999999999999999999999-01-01", DateTextError::Invalid),
            ("+99999999999999999999-01-01", DateTextError::OutOfRange),
        ] {
            assert_eq!(read_date(text), Err(error), "{text:?}");
        }
        for (error, message) in [
            (DateTextError::OutOfRange, "input is out of range"),
            (DateTextError::Invalid, "input contains invalid characters"),
            (DateTextError::TooShort, "premature end of input"),
            (DateTextError::TooLong, "trailing input"),
        ] {
            assert_eq!(error.to_string(), message);
        }
    }

    #[test]
    fn dates_reject_other_text() {
        for text in [
            "",
            "2026",
            "2026-03",
            "02026-03-04",
            "2026-003-04",
            "2026-03-004",
            "2026-03-",
            "2026--04",
            "-03-04",
            "+-03-04",
            "2026-02-30",
            "2026-13-01",
            "2026 -03-04",
            "2026-03-04 ",
            "2026/03/04",
            "2026-03-04T00:00",
            "+10000-01-01",
            "-10000-01-01",
            "+99999999-01-01",
            "2026-+3-04",
            "2026-03-+4",
        ] {
            assert_eq!(parse_date(text), None, "{text:?}");
        }
    }
}
