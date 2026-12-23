//! The RFC 3339 text of timestamps on the wire.
//!
//! The text stays as chrono wrote it before the switch to jiff (ADR 0061):
//! UTC with `Z`, no fraction for a whole second, otherwise three, six or nine
//! digits, and a year with four digits, or a sign and four digits before
//! year 0. jiff's own text trims the fraction to its last nonzero digit and
//! gives such a year six digits.
//!
//! Reading accepts what chrono wrote and the RFC 3339 spellings other writers
//! use: `T`, `t` or a space between date and time, `Z`, `z` or a numeric
//! offset, and a fraction of any length, of which the first nine digits
//! count. A leap second, `:60`, is the first instant of the next minute, as
//! chrono stored it.
//!
//! chrono's relaxed reading also accepted these, and no client writes them,
//! so this reader refuses them:
//!
//! - whitespace before each number of the date or time, after the year,
//!   month, hour and minute numbers, and before or after the offset
//! - one-digit hour, minute or second fields
//! - a `UTC` suffix in any letter case, such as `utc`
//! - spaces or repeated separators in the offset, such as `+01 00`,
//!   `+01 :00`, `+01::00` and `+01: :00`
//! - U+2212 MINUS SIGN as the offset sign
//!
//! chrono's strict reading, which the CLI used, also accepted U+2212 as the
//! offset sign. [`parse_strict`] refuses it.
//!
//! For text this reader refuses, the reason can differ from chrono's. The server
//! answers every unreadable request with a fixed message, so another kind
//! shows only where a client reads the text: a decode error,
//! `invalid server response: ...`, or the CLI's error for a malformed preview
//! token. Text this reader accepts reads as the same instant as chrono read
//! it.

use std::fmt;

use jiff::Timestamp;
use jiff::civil::{Date, DateTime, Time};
use jiff::tz::Offset;
use tracker_domain::calendar::{format_date, parse_date};

/// Why text is no timestamp. The messages are chrono's.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum TimestampError {
    /// A field holds a value outside its range, or the instant lies outside
    /// years -9999 to 9999.
    OutOfRange,
    /// A character is not where the format allows it.
    Invalid,
    /// The text ends before the timestamp does.
    TooShort,
    /// Text follows the timestamp.
    TooLong,
}

impl fmt::Display for TimestampError {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        formatter.write_str(match self {
            Self::OutOfRange => "input is out of range",
            Self::Invalid => "input contains invalid characters",
            Self::TooShort => "premature end of input",
            Self::TooLong => "trailing input",
        })
    }
}

impl std::error::Error for TimestampError {}

/// How many fraction digits the text has.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Fraction {
    /// None for a whole second, otherwise three, six or nine digits.
    Shortest,
    /// Always six digits, cutting finer ones.
    Microseconds,
}

fn write(timestamp: Timestamp, fraction: Fraction, utc: &str) -> String {
    let local = Offset::UTC.to_datetime(timestamp);
    let nanos = local.subsec_nanosecond();
    let fraction = match fraction {
        Fraction::Microseconds => format!(".{:06}", nanos / 1_000),
        Fraction::Shortest if nanos == 0 => String::new(),
        Fraction::Shortest if nanos % 1_000_000 == 0 => format!(".{:03}", nanos / 1_000_000),
        Fraction::Shortest if nanos % 1_000 == 0 => format!(".{:06}", nanos / 1_000),
        Fraction::Shortest => format!(".{nanos:09}"),
    };
    format!(
        "{}T{:02}:{:02}:{:02}{fraction}{utc}",
        format_date(local.date()),
        local.hour(),
        local.minute(),
        local.second(),
    )
}

/// The wire text of JSON bodies, such as `2026-11-18T09:30:00.100Z`.
pub fn format(timestamp: Timestamp) -> String {
    write(timestamp, Fraction::Shortest, "Z")
}

/// The wire text of query strings, such as `2026-11-18T09:30:00.100+00:00`.
pub fn format_with_offset(timestamp: Timestamp) -> String {
    write(timestamp, Fraction::Shortest, "+00:00")
}

/// The text with six fraction digits, such as `2026-11-18T09:30:00.100000Z`,
/// which the bridge gives the apps.
pub fn format_microseconds(timestamp: Timestamp) -> String {
    write(timestamp, Fraction::Microseconds, "Z")
}

/// Reads a timestamp in any spelling this module accepts.
pub fn parse(text: &str) -> Result<Timestamp, TimestampError> {
    Reader::new(text, Strictness::Relaxed).timestamp()
}

/// Reads strict RFC 3339: a four-digit year, two-digit fields and an offset
/// with a colon, as chrono's `parse_from_rfc3339` did for the CLI, except
/// that U+2212 is no offset sign.
pub fn parse_strict(text: &str) -> Result<Timestamp, TimestampError> {
    Reader::new(text, Strictness::Strict).timestamp()
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Strictness {
    /// Also a signed or short year, one-digit month and day, and an offset
    /// without a colon.
    Relaxed,
    Strict,
}

struct Reader<'a> {
    rest: &'a str,
    strictness: Strictness,
}

impl<'a> Reader<'a> {
    fn new(text: &'a str, strictness: Strictness) -> Self {
        Self {
            rest: text,
            strictness,
        }
    }

    fn timestamp(mut self) -> Result<Timestamp, TimestampError> {
        let date = self.date()?;
        match self.next()? {
            b'T' | b't' | b' ' => {}
            _ => return Err(TimestampError::Invalid),
        }
        let (hour, minute, second) = self.clock()?;
        let nanos = self.fraction()?;
        let offset = self.offset()?;
        if !self.rest.is_empty() {
            return Err(TimestampError::TooLong);
        }
        instant(date, hour, minute, second, nanos, offset)
    }

    /// Hour, minute and second, such as `22:13:20`.
    fn clock(&mut self) -> Result<(i8, i8, i8), TimestampError> {
        let hour = self.two_digits()?;
        self.literal(b':')?;
        let minute = self.two_digits()?;
        self.literal(b':')?;
        Ok((hour, minute, self.two_digits()?))
    }

    /// The date up to the separator before the time.
    fn date(&mut self) -> Result<Date, TimestampError> {
        let Some(end) = self.rest.find(['T', 't', ' ']) else {
            return Err(
                if self.rest.is_empty() || date_without_spaces(self.rest).is_some() {
                    TimestampError::TooShort
                } else {
                    TimestampError::Invalid
                },
            );
        };
        let (text, rest) = self.rest.split_at(end);
        self.rest = rest;
        let strict_shape = text.len() == 10
            && text.bytes().enumerate().all(|(index, byte)| match index {
                4 | 7 => byte == b'-',
                _ => byte.is_ascii_digit(),
            });
        if self.strictness == Strictness::Strict && !strict_shape {
            return Err(TimestampError::Invalid);
        }
        date_without_spaces(text).ok_or(if strict_shape {
            TimestampError::OutOfRange
        } else {
            TimestampError::Invalid
        })
    }

    /// The next character as a byte. A character outside ASCII becomes a
    /// byte no field accepts, so it reads as invalid instead of splitting
    /// the character.
    fn next(&mut self) -> Result<u8, TimestampError> {
        let mut chars = self.rest.chars();
        let character = chars.next().ok_or(TimestampError::TooShort)?;
        self.rest = chars.as_str();
        Ok(if character.is_ascii() {
            character as u8
        } else {
            u8::MAX
        })
    }

    fn literal(&mut self, expected: u8) -> Result<(), TimestampError> {
        if self.next()? == expected {
            Ok(())
        } else {
            Err(TimestampError::Invalid)
        }
    }

    fn two_digits(&mut self) -> Result<i8, TimestampError> {
        let tens = self.next()?;
        let ones = self.next()?;
        if tens.is_ascii_digit() && ones.is_ascii_digit() {
            Ok(((tens - b'0') * 10 + (ones - b'0')) as i8)
        } else {
            Err(TimestampError::Invalid)
        }
    }

    /// The nanoseconds of an optional fraction; digits past the ninth are cut.
    fn fraction(&mut self) -> Result<i32, TimestampError> {
        let Some(rest) = self.rest.strip_prefix('.') else {
            return Ok(0);
        };
        let digits = rest.bytes().take_while(u8::is_ascii_digit).count();
        if digits == 0 {
            self.rest = rest;
            return Err(if rest.is_empty() {
                TimestampError::TooShort
            } else {
                TimestampError::Invalid
            });
        }
        let kept = &rest[..digits.min(9)];
        let nanos = kept
            .bytes()
            .fold(0, |value, byte| value * 10 + i32::from(byte - b'0'))
            * 10_i32.pow(9 - kept.len() as u32);
        self.rest = &rest[digits..];
        Ok(nanos)
    }

    /// The offset east of UTC in seconds.
    fn offset(&mut self) -> Result<i32, TimestampError> {
        let sign = match self.next()? {
            b'Z' | b'z' => return Ok(0),
            b'+' => 1,
            b'-' => -1,
            _ => return Err(TimestampError::Invalid),
        };
        let hours = self.two_digits()?;
        self.offset_colon()?;
        let minutes = self.two_digits()?;
        if hours > 23 || minutes > 59 {
            return Err(TimestampError::OutOfRange);
        }
        Ok(sign * (i32::from(hours) * 3600 + i32::from(minutes) * 60))
    }

    /// The colon between offset hours and minutes, which only strict
    /// reading requires.
    fn offset_colon(&mut self) -> Result<(), TimestampError> {
        if let Some(rest) = self.rest.strip_prefix(':') {
            self.rest = rest;
            Ok(())
        } else if self.strictness == Strictness::Relaxed {
            Ok(())
        } else if self.rest.is_empty() {
            Err(TimestampError::TooShort)
        } else {
            Err(TimestampError::Invalid)
        }
    }
}

/// The date of a timestamp. Unlike the date options of the CLI and the TUI,
/// it allows no whitespace.
fn date_without_spaces(text: &str) -> Option<Date> {
    if text.contains(char::is_whitespace) {
        None
    } else {
        parse_date(text)
    }
}

/// The instant of a date and time read at `offset` seconds east of UTC. A
/// leap second is the next minute's first second, as chrono stored it.
fn instant(
    date: Date,
    hour: i8,
    minute: i8,
    second: i8,
    nanos: i32,
    offset: i32,
) -> Result<Timestamp, TimestampError> {
    let leap = second == 60;
    let time = Time::new(hour, minute, if leap { 59 } else { second }, nanos)
        .map_err(|_| TimestampError::OutOfRange)?;
    let instant = Offset::from_seconds(offset)
        .and_then(|offset| offset.to_timestamp(DateTime::from_parts(date, time)))
        .map_err(|_| TimestampError::OutOfRange)?;
    let leap_second = jiff::SignedDuration::from_secs(i64::from(leap));
    instant
        .checked_add(leap_second)
        .map_err(|_| TimestampError::OutOfRange)
}

/// Serde for a timestamp field in its wire text.
pub mod serde_text {
    use jiff::Timestamp;
    use serde::{Deserializer, Serializer, de};

    pub fn serialize<S: Serializer>(
        timestamp: &Timestamp,
        serializer: S,
    ) -> Result<S::Ok, S::Error> {
        serializer.serialize_str(&super::format(*timestamp))
    }

    pub fn deserialize<'de, D: Deserializer<'de>>(deserializer: D) -> Result<Timestamp, D::Error> {
        deserializer.deserialize_str(TextVisitor)
    }

    struct TextVisitor;

    impl de::Visitor<'_> for TextVisitor {
        type Value = Timestamp;

        fn expecting(&self, formatter: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
            formatter.write_str("an RFC 3339 formatted date and time string")
        }

        fn visit_str<E: de::Error>(self, text: &str) -> Result<Timestamp, E> {
            super::parse(text).map_err(E::custom)
        }
    }
}

/// Serde for an optional timestamp field in its wire text. Give the field
/// `#[serde(default)]` so that it may be absent.
pub mod optional_serde_text {
    use jiff::Timestamp;
    use serde::{Deserialize, Deserializer, Serializer};

    pub fn serialize<S: Serializer>(
        timestamp: &Option<Timestamp>,
        serializer: S,
    ) -> Result<S::Ok, S::Error> {
        match timestamp {
            Some(timestamp) => serializer.serialize_some(&super::format(*timestamp)),
            None => serializer.serialize_none(),
        }
    }

    pub fn deserialize<'de, D: Deserializer<'de>>(
        deserializer: D,
    ) -> Result<Option<Timestamp>, D::Error> {
        #[derive(Deserialize)]
        struct Text(#[serde(with = "super::serde_text")] Timestamp);
        Ok(Option::<Text>::deserialize(deserializer)?.map(|Text(timestamp)| timestamp))
    }
}

#[cfg(test)]
mod tests {
    use proptest::prelude::*;

    use super::*;

    fn instant(seconds: i64, nanos: i32) -> Timestamp {
        Timestamp::new(seconds, nanos).unwrap()
    }

    #[test]
    fn the_three_forms_differ_only_in_fraction_and_suffix() {
        let at = instant(100, 120_000);
        assert_eq!(format(at), "1970-01-01T00:01:40.000120Z");
        assert_eq!(format_with_offset(at), "1970-01-01T00:01:40.000120+00:00");
        assert_eq!(format_microseconds(at), "1970-01-01T00:01:40.000120Z");
        let at = instant(100, 0);
        assert_eq!(format(at), "1970-01-01T00:01:40Z");
        assert_eq!(format_with_offset(at), "1970-01-01T00:01:40+00:00");
        assert_eq!(format_microseconds(at), "1970-01-01T00:01:40.000000Z");
        let at = instant(-1, 999_999_999);
        assert_eq!(format_microseconds(at), "1969-12-31T23:59:59.999999Z");
        assert_eq!(format(Timestamp::MIN), "-9999-01-02T01:59:59Z");
        assert_eq!(format(Timestamp::MAX), "9999-12-30T22:00:00.999999999Z");
    }

    #[test]
    fn written_text_reads_back_to_the_same_instant() {
        for at in [
            Timestamp::MIN,
            Timestamp::MAX,
            instant(-62_198_755_200, 0),
            instant(-1, 999_999_999),
            instant(1_700_000_000, 123_456_789),
        ] {
            assert_eq!(parse(&format(at)), Ok(at));
            assert_eq!(parse(&format_with_offset(at)), Ok(at));
        }
    }

    #[test]
    fn fractions_keep_their_first_nine_digits() {
        for (text, nanos) in [
            ("2023-11-14T22:13:20.5Z", 500_000_000),
            ("2023-11-14T22:13:20.000000001Z", 1),
            ("2023-11-14T22:13:20.9999999999Z", 999_999_999),
        ] {
            assert_eq!(parse(text), Ok(instant(1_700_000_000, nanos)), "{text}");
        }
    }

    /// Text from a request may hold any character, and one outside ASCII
    /// is refused with chrono's reason, without a panic.
    #[test]
    fn characters_outside_ascii_are_invalid() {
        for text in [
            "2026-01-02T\u{e9}0:00:00Z",
            "2026-01-02T00:\u{e9}0:00Z",
            "2026-01-02T00:00:00\u{e9}",
            "2026-01-02T00:00:00+\u{a0}1:00",
            "2026-01-02T00:00:00+01:\u{e9}0",
            "2026-01-02T00:00:00.5\u{e9}",
            "2026-01-02\u{a0}00:00:00Z",
        ] {
            for read in [parse, parse_strict] {
                assert_eq!(read(text), Err(TimestampError::Invalid), "{text:?}");
            }
        }
        for read in [parse, parse_strict] {
            assert_eq!(
                read("2026-01-02T00:00:00Z\u{e9}"),
                Err(TimestampError::TooLong)
            );
        }
    }

    #[test]
    fn a_leap_second_is_the_first_second_of_the_next_minute() {
        assert_eq!(
            parse("2016-12-31T23:59:60.5Z"),
            Ok(instant(1_483_228_800, 500_000_000))
        );
        assert_eq!(
            parse_strict("2016-12-31T23:59:60Z"),
            Ok(instant(1_483_228_800, 0))
        );
        assert_eq!(
            parse("9999-12-30T21:59:60Z").map(format),
            Ok("9999-12-30T22:00:00Z".to_owned())
        );
        assert_eq!(
            parse("9999-12-30T22:00:60Z"),
            Err(TimestampError::OutOfRange)
        );
    }

    #[test]
    fn offsets_shift_the_instant() {
        let expected = instant(1_700_000_000, 0);
        for text in [
            "2023-11-15T00:13:20+02:00",
            "2023-11-14T17:13:20-05:00",
            "2023-11-15T12:12:20+13:59",
            "2023-11-13T22:14:20-23:59",
        ] {
            assert_eq!(parse(text), Ok(expected), "{text}");
            assert_eq!(parse_strict(text), Ok(expected), "{text}");
        }
        assert_eq!(parse("2023-11-15T00:13:20+0200"), Ok(expected));
    }

    #[test]
    fn relaxed_reading_accepts_short_and_signed_years() {
        for (text, expected) in [
            ("2023-1-1T00:00:00Z", "2023-01-01T00:00:00Z"),
            ("+002023-01-01T00:00:00Z", "2023-01-01T00:00:00Z"),
            ("-0001-01-01T00:00:00Z", "-0001-01-01T00:00:00Z"),
            ("23-01-01T00:00:00Z", "0023-01-01T00:00:00Z"),
        ] {
            assert_eq!(parse(text).map(format), Ok(expected.to_owned()), "{text}");
            assert!(parse_strict(text).is_err(), "{text}");
        }
    }

    /// chrono skipped whitespace before each date number; this reader
    /// refuses it, though the CLI and TUI date options still allow it.
    #[test]
    fn whitespace_in_the_date_is_refused() {
        for text in [
            "2026-\t03-04T00:00:00Z",
            "2026-\u{a0}03-04T00:00:00Z",
            "2026- 03-04T00:00:00Z",
            "\t2026-03-04T00:00:00Z",
            "2026-03-\u{a0}04",
        ] {
            assert_eq!(parse(text), Err(TimestampError::Invalid), "{text:?}");
            assert_eq!(parse_strict(text), Err(TimestampError::Invalid), "{text:?}");
        }
    }

    /// Each spelling the module doc lists as accepted by chrono and refused
    /// here.
    #[test]
    fn chronos_other_spellings_are_refused() {
        for text in [
            "2026 -01-02T03:04:05Z",
            "2026-01 -02T03:04:05Z",
            "2026-01-02T 03:04:05Z",
            "2026-01-02T03 :04:05Z",
            "2026-01-02T03:04 :05Z",
            "2026-01-02T03: 04:05Z",
            "2026-01-02T03:04: 05Z",
            "2026-01-02T03:04:05 +01:00",
            "2026-01-02T03:04:05+01:00 ",
            "2026-01-02T3:04:05Z",
            "2026-01-02T03:4:05Z",
            "2026-01-02T03:04:5Z",
            "2026-01-02T03:04:05UTC",
            "2026-01-02T03:04:05utc",
            "2026-01-02T03:04:05+01 00",
            "2026-01-02T03:04:05+01 :00",
            "2026-01-02T03:04:05+01: 00",
            "2026-01-02T03:04:05+01::00",
            "2026-01-02T03:04:05+01: :00",
            "2026-01-02T03:04:05\u{2212}01:00",
        ] {
            assert!(parse(text).is_err(), "{text:?}");
        }
        assert_eq!(
            parse_strict("2026-01-02T03:04:05\u{2212}01:00"),
            Err(TimestampError::Invalid)
        );
    }

    #[test]
    fn unreadable_text_names_what_is_wrong() {
        for (text, error) in [
            ("", TimestampError::TooShort),
            ("2023-11-14", TimestampError::TooShort),
            ("2023-11-14T", TimestampError::TooShort),
            ("2023-11-14T22:13", TimestampError::TooShort),
            ("2023-11-14T22:13:20", TimestampError::TooShort),
            ("2023-11-14T22:13:20.", TimestampError::TooShort),
            ("2023-11-14T22:13:20+02", TimestampError::TooShort),
            ("2023-11-14T22:13:20+02:0", TimestampError::TooShort),
            ("2023-11-14x22:13:20Z", TimestampError::Invalid),
            ("2023/11/14T22:13:20Z", TimestampError::Invalid),
            ("2023-11-14T2a:13:20Z", TimestampError::Invalid),
            ("2023-11-14T22-13:20Z", TimestampError::Invalid),
            ("2023-11-14T22:13-20Z", TimestampError::Invalid),
            ("2023-11-14T22:13:20.Z", TimestampError::Invalid),
            ("2023-11-14T22:13:20UTC", TimestampError::Invalid),
            ("2023-11-14T22:13:20 Z", TimestampError::Invalid),
            ("2023-11-14T22:13:20+0a:00", TimestampError::Invalid),
            ("2023-11-14T22:13:20+01::00", TimestampError::Invalid),
            ("2023-11-14T22:13:20Z ", TimestampError::TooLong),
            ("2023-11-14T22:13:20Z[UTC]", TimestampError::TooLong),
            ("2023-11-14T22:13:20Zz", TimestampError::TooLong),
            ("2023-11-31T22:13:20Z", TimestampError::OutOfRange),
            ("2023-11-14T24:00:00Z", TimestampError::OutOfRange),
            ("2023-11-14T22:60:00Z", TimestampError::OutOfRange),
            ("2023-11-14T22:13:61Z", TimestampError::OutOfRange),
            ("2023-11-14T22:13:20+24:00", TimestampError::OutOfRange),
            ("2023-11-14T22:13:20+02:60", TimestampError::OutOfRange),
            ("9999-12-31T00:00:00Z", TimestampError::OutOfRange),
            ("-9999-01-01T00:00:00Z", TimestampError::OutOfRange),
            ("+10000-01-01T00:00:00Z", TimestampError::Invalid),
        ] {
            assert_eq!(parse(text), Err(error), "{text:?}");
        }
        assert_eq!(
            parse_strict("2023-11-14T22:13:20+0200"),
            Err(TimestampError::Invalid)
        );
        assert_eq!(
            parse_strict("2023-11-14T22:13:20+02"),
            Err(TimestampError::TooShort)
        );
        assert_eq!(
            parse_strict("2023-11-31T22:13:20Z"),
            Err(TimestampError::OutOfRange)
        );
    }

    #[test]
    fn serde_errors_read_like_chrono() {
        #[derive(Debug, serde::Deserialize)]
        struct Field(#[serde(with = "serde_text")] Timestamp);
        let Field(read) = serde_json::from_str("\"1970-01-01T00:01:40Z\"").unwrap();
        assert_eq!(read, instant(100, 0));
        let error = serde_json::from_str::<Field>("5").unwrap_err().to_string();
        assert!(
            error.contains("expected an RFC 3339 formatted date and time string"),
            "{error}"
        );
        let error = serde_json::from_str::<Field>("\"noon\"")
            .unwrap_err()
            .to_string();
        assert!(
            error.starts_with("input contains invalid characters"),
            "{error}"
        );
    }

    #[test]
    fn errors_read_like_chrono() {
        for (error, message) in [
            (TimestampError::OutOfRange, "input is out of range"),
            (TimestampError::Invalid, "input contains invalid characters"),
            (TimestampError::TooShort, "premature end of input"),
            (TimestampError::TooLong, "trailing input"),
        ] {
            assert_eq!(error.to_string(), message);
        }
    }

    /// Any instant jiff supports, half of them at a whole second, millisecond
    /// or microsecond, which have shorter texts.
    fn instants() -> impl Strategy<Value = Timestamp> {
        let units = prop_oneof![
            3 => Just(1),
            1 => Just(1_000),
            1 => Just(1_000_000),
            1 => Just(1_000_000_000),
        ];
        let nanoseconds = Timestamp::MIN.as_nanosecond()..=Timestamp::MAX.as_nanosecond();
        (nanoseconds, units).prop_map(|(nanoseconds, unit): (i128, i128)| {
            // Cutting toward the epoch stays in range.
            Timestamp::from_nanosecond(nanoseconds / unit * unit).unwrap()
        })
    }

    proptest! {
        #[test]
        fn every_instant_reads_back_from_its_text(at in instants()) {
            prop_assert_eq!(parse(&format(at)), Ok(at));
            prop_assert_eq!(parse(&format_with_offset(at)), Ok(at));
            let microseconds = parse(&format_microseconds(at)).unwrap();
            let cut = at.as_nanosecond() - microseconds.as_nanosecond();
            prop_assert!((0..1_000).contains(&cut), "{} nanoseconds cut", cut);
        }

        /// Text from a request can hold any character, and reading it must
        /// not panic. Random text fails at its first character, so this
        /// replaces one character of a timestamp.
        #[test]
        fn damaged_text_never_panics_and_strict_reading_agrees_with_relaxed(
            at in instants(),
            position in any::<prop::sample::Index>(),
            character in prop_oneof![any::<char>(), prop::char::range(' ', '~')],
        ) {
            let mut characters: Vec<char> = format_with_offset(at).chars().collect();
            let position = position.index(characters.len());
            characters[position] = character;
            let text: String = characters.into_iter().collect();
            let relaxed = parse(&text);
            if let Ok(strict) = parse_strict(&text) {
                prop_assert_eq!(relaxed, Ok(strict));
            }
        }
    }
}
