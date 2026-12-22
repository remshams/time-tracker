//! The text form of calendar dates.
//!
//! The text stays as chrono wrote and read it before the switch to jiff
//! (ADR 0060), because note keys, wire values and screens show it: four year
//! digits for years 0 to 9999, and a sign before an earlier year, such as
//! `-0001`. jiff's own form for such a year has six digits. Time zone names
//! match their letter case, as chrono-tz's did.

use std::fmt;

use jiff::civil::Date;
use jiff::tz::TimeZone;

/// A calendar year as dates show it: `2026`, `0026` or `-0001`.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Year(pub i16);

impl fmt::Display for Year {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        if self.0 >= 0 {
            write!(formatter, "{:04}", self.0)
        } else {
            write!(formatter, "{:+05}", self.0)
        }
    }
}

/// Writes `date` as `YYYY-MM-DD`.
pub fn format_date(date: Date) -> String {
    format!(
        "{}-{:02}-{:02}",
        Year(date.year()),
        date.month(),
        date.day()
    )
}

/// Reads a date written as year, month and day with hyphens between them.
///
/// Like chrono's `%Y-%m-%d`, the month and day may have one digit, a year
/// without a sign one to four, and a year with a sign any number. The result
/// must be a real date. Whitespace is not allowed.
pub fn parse_date(text: &str) -> Option<Date> {
    let (year, rest) = parse_year(text)?;
    let rest = rest.strip_prefix('-')?;
    let (month, rest) = rest.split_once('-')?;
    let month = short_number(month)?;
    let day = short_number(rest)?;
    Date::new(year, month, day).ok()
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

/// The year at the start of `text` and the text after it.
fn parse_year(text: &str) -> Option<(i16, &str)> {
    let (sign, unsigned) = match text.as_bytes().first()? {
        b'+' => (1, &text[1..]),
        b'-' => (-1, &text[1..]),
        _ => (0, text),
    };
    let digits = unsigned.bytes().take_while(u8::is_ascii_digit).count();
    let longest = if sign == 0 { 4 } else { usize::MAX };
    if digits == 0 || digits > longest {
        return None;
    }
    let magnitude: i16 = unsigned[..digits].parse().ok()?;
    let year = if sign < 0 { -magnitude } else { magnitude };
    Some((year, &unsigned[digits..]))
}

/// One or two ASCII digits.
fn short_number(text: &str) -> Option<i8> {
    if (1..=2).contains(&text.len()) && text.bytes().all(|byte| byte.is_ascii_digit()) {
        text.parse().ok()
    } else {
        None
    }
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
            " 2026-03-04",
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
