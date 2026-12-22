use jiff::civil::{Date, DateTime};
use jiff::tz::{AmbiguousOffset, TimeZone};
use jiff::{SignedDuration, Timestamp};
use tracker_domain::calendar::Year;

/// One bounded timestamp input with a character-indexed cursor.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct TimestampInput {
    text: String,
    initial_text: String,
    cursor: usize,
    adjusted_instant: Option<Timestamp>,
}

impl TimestampInput {
    pub(crate) const MAX_LEN: usize = 19;

    pub(crate) fn new(text: String) -> Self {
        let cursor = text.chars().count();
        Self {
            initial_text: text.clone(),
            text,
            cursor,
            adjusted_instant: None,
        }
    }

    pub fn text(&self) -> &str {
        &self.text
    }

    pub fn cursor(&self) -> usize {
        self.cursor
    }

    pub(crate) fn insert(&mut self, character: char) {
        if self.text.chars().count() >= Self::MAX_LEN || !is_timestamp_character(character) {
            return;
        }
        let byte = byte_index(&self.text, self.cursor);
        self.text.insert(byte, character);
        self.cursor += 1;
        self.adjusted_instant = None;
    }

    pub(crate) fn backspace(&mut self) {
        if self.cursor == 0 {
            return;
        }
        let end = byte_index(&self.text, self.cursor);
        let start = byte_index(&self.text, self.cursor - 1);
        self.text.replace_range(start..end, "");
        self.cursor -= 1;
        self.adjusted_instant = None;
    }

    pub(crate) fn delete(&mut self) {
        if self.cursor == self.text.chars().count() {
            return;
        }
        let start = byte_index(&self.text, self.cursor);
        let end = byte_index(&self.text, self.cursor + 1);
        self.text.replace_range(start..end, "");
        self.adjusted_instant = None;
    }

    pub(crate) fn move_left(&mut self) {
        self.cursor = self.cursor.saturating_sub(1);
    }

    pub(crate) fn move_right(&mut self) {
        self.cursor = self.cursor.saturating_add(1).min(self.text.chars().count());
    }

    pub(crate) fn replace_with_adjustment(&mut self, text: String, instant: Timestamp) {
        self.cursor = text.chars().count();
        self.text = text;
        self.adjusted_instant = Some(instant);
    }

    pub(crate) fn is_unchanged(&self) -> bool {
        self.adjusted_instant.is_none() && self.text == self.initial_text
    }
}

fn byte_index(text: &str, character_index: usize) -> usize {
    text.char_indices()
        .nth(character_index)
        .map_or(text.len(), |(index, _)| index)
}

pub(crate) fn is_timestamp_character(character: char) -> bool {
    character.is_ascii_digit() || matches!(character, '+' | '-' | ':' | ' ')
}

/// Formats an instant in `timezone` as a local minute timestamp.
pub(crate) fn local_time(at: Timestamp, timezone: &TimeZone) -> String {
    correction_timestamp(at, timezone)
}

pub(crate) const OUTSIDE_EDITABLE_RANGE: &str = "Timestamp is outside editable range";
const LOCAL_MINUTE_FORMAT: &str = "Use YYYY-MM-DD HH:MM";

pub(crate) fn startup_timezone() -> (TimeZone, Option<&'static str>) {
    let environment = std::env::var("TZ").ok();
    let system = iana_time_zone::get_timezone().ok();
    resolve_timezone(environment.as_deref(), system.as_deref())
}

pub(crate) fn resolve_timezone(
    environment: Option<&str>,
    system: Option<&str>,
) -> (TimeZone, Option<&'static str>) {
    let from_environment = environment.and_then(parse_timezone_name);
    let from_system = system.and_then(parse_timezone_name);
    match from_environment.or(from_system) {
        Some(timezone) => (timezone, None),
        None => (
            TimeZone::UTC,
            Some("Could not detect an IANA timezone; using UTC for this session."),
        ),
    }
}

pub(crate) fn parse_timezone_name(value: &str) -> Option<TimeZone> {
    let value = value.strip_prefix(':').unwrap_or(value);
    let value = [
        "/usr/share/zoneinfo/",
        "../usr/share/zoneinfo/",
        "/usr/share/lib/zoneinfo/",
        "/etc/zoneinfo/",
        "../etc/zoneinfo/",
        "/var/db/timezone/zoneinfo/",
        "zoneinfo/",
    ]
    .iter()
    .find_map(|prefix| value.strip_prefix(prefix))
    .unwrap_or(value);
    let value = value
        .strip_prefix("posix/")
        .or_else(|| value.strip_prefix("right/"))
        .unwrap_or(value);
    tracker_domain::calendar::time_zone(value)
}

/// The local minute of `at` in `timezone`, such as `2026-03-29 03:00`. A
/// year before 0 has a sign, such as `-0001-01-02 03:04`.
pub(crate) fn correction_timestamp(at: Timestamp, timezone: &TimeZone) -> String {
    let local = timezone.to_datetime(at);
    format!(
        "{}-{:02}-{:02} {:02}:{:02}",
        Year(local.year()),
        local.month(),
        local.day(),
        local.hour(),
        local.minute()
    )
}

/// The local minute that `text` names, written exactly as
/// [`correction_timestamp`] writes it.
///
/// A year that only chrono could hold, such as `+10000`, keeps its earlier
/// answer: the timestamp is outside the editable range.
fn parse_local_minute(text: &str) -> Result<DateTime, &'static str> {
    let (year, [month, day, hour, minute]) =
        local_minute_fields(text).ok_or(LOCAL_MINUTE_FORMAT)?;
    let year = chrono_year(year).ok_or(LOCAL_MINUTE_FORMAT)?;
    // Check the month and day in a year with the same leap rule, so that an
    // impossible date reads as a format error even outside the range.
    Date::new(same_leap_rule_year(year), month, day).map_err(|_| LOCAL_MINUTE_FORMAT)?;
    if hour > 23 || minute > 59 {
        return Err(LOCAL_MINUTE_FORMAT);
    }
    let year = i16::try_from(year).map_err(|_| OUTSIDE_EDITABLE_RANGE)?;
    Date::new(year, month, day)
        .map(|date| date.at(hour, minute, 0, 0))
        .map_err(|_| OUTSIDE_EDITABLE_RANGE)
}

/// The year text and the two-digit month, day, hour and minute of
/// `YEAR-MM-DD HH:MM`.
fn local_minute_fields(text: &str) -> Option<(&str, [i8; 4])> {
    let (date, time) = text.split_once(' ')?;
    let (hour, minute) = time.split_once(':')?;
    let mut fields = date.rsplitn(3, '-');
    let (day, month, year) = (fields.next()?, fields.next()?, fields.next()?);
    let [month, day, hour, minute] = [month, day, hour, minute].map(two_digits);
    Some((year, [month?, day?, hour?, minute?]))
}

/// A year from 1900 to 2004 with the same leap year rule as `year`.
fn same_leap_rule_year(year: i64) -> i16 {
    if year % 400 == 0 {
        2000
    } else if year % 100 == 0 {
        1900
    } else if year % 4 == 0 {
        2004
    } else {
        2001
    }
}

/// A year in chrono's `%Y` form: four digits from 0 to 9999, otherwise a
/// sign and at least four digits.
fn chrono_year(text: &str) -> Option<i64> {
    let (negative, digits) = match text.as_bytes().first()? {
        b'+' => (false, &text[1..]),
        b'-' => (true, &text[1..]),
        _ => (false, text),
    };
    if digits.len() < 4 || !digits.bytes().all(|byte| byte.is_ascii_digit()) {
        return None;
    }
    let magnitude: i64 = digits.parse().ok()?;
    let year = if negative { -magnitude } else { magnitude };
    let canonical = if (0..=9999).contains(&year) {
        format!("{year:04}")
    } else {
        format!("{year:+05}")
    };
    (canonical == text).then_some(year)
}

/// Two ASCII digits.
fn two_digits(text: &str) -> Option<i8> {
    (text.len() == 2 && text.bytes().all(|byte| byte.is_ascii_digit()))
        .then(|| text.parse().ok())
        .flatten()
}

pub(crate) fn parse_correction_timestamp(
    text: &str,
    timezone: &TimeZone,
    original: Option<Timestamp>,
) -> Result<Timestamp, &'static str> {
    let local = parse_local_minute(text)?;
    let offset = match timezone.to_ambiguous_timestamp(local).offset() {
        AmbiguousOffset::Unambiguous { offset } => offset,
        AmbiguousOffset::Fold { before, after } => {
            let wanted = original.map(|at| timezone.to_offset(at));
            match (wanted == Some(before), wanted == Some(after)) {
                (true, false) => before,
                (false, true) => after,
                _ => return Err("Ambiguous local time"),
            }
        }
        AmbiguousOffset::Gap { .. } => return Err("Local time does not exist"),
    };
    offset
        .to_timestamp(local)
        .map_err(|_| OUTSIDE_EDITABLE_RANGE)
}

pub(crate) fn resolve_correction_timestamp(
    input: &TimestampInput,
    timezone: &TimeZone,
    original: Timestamp,
) -> Result<Timestamp, &'static str> {
    if let Some(instant) = input.adjusted_instant {
        Ok(instant)
    } else if input.is_unchanged() {
        Ok(original)
    } else {
        parse_correction_timestamp(input.text(), timezone, Some(original))
    }
}

pub(crate) fn adjusted_correction_timestamp(
    input: &TimestampInput,
    delta: SignedDuration,
    timezone: &TimeZone,
    original: Timestamp,
) -> Result<(String, Timestamp), &'static str> {
    let timestamp = match input.adjusted_instant {
        Some(instant) => instant,
        None => parse_correction_timestamp(input.text(), timezone, Some(original))?,
    };
    let adjusted = timestamp
        .checked_add(delta)
        .map_err(|_| "Timestamp is out of range")?;
    let text = correction_timestamp(adjusted, timezone);
    if parse_correction_timestamp(&text, timezone, Some(adjusted)) != Ok(adjusted) {
        return Err("Adjustment cannot be represented as a local minute");
    }
    Ok((text, adjusted))
}

#[cfg(test)]
mod rendering_tests {
    use super::*;
    use crate::test_support::at;
    use jiff::tz::Offset;

    fn fixed(seconds: i32) -> TimeZone {
        TimeZone::fixed(Offset::from_seconds(seconds).unwrap())
    }

    #[test]
    fn local_times_render_as_local_minutes() {
        assert_eq!(local_time(at(0), &fixed(2 * 3600)), "1970-01-01 02:00");
        assert_eq!(
            local_time(at(0), &fixed(-(5 * 3600 + 1800))),
            "1969-12-31 18:30"
        );
        assert_eq!(local_time(at(0), &fixed(0)), "1970-01-01 00:00");
    }

    #[test]
    fn local_times_render_signed_years_before_year_zero() {
        for (year, expected) in [
            (-9999, "-9999-01-02 03:04"),
            (-1, "-0001-01-02 03:04"),
            (0, "0000-01-02 03:04"),
            (9999, "9999-01-02 03:04"),
        ] {
            let instant = TimeZone::UTC
                .to_timestamp(jiff::civil::date(year, 1, 2).at(3, 4, 0, 0))
                .unwrap();
            assert_eq!(local_time(instant, &TimeZone::UTC), expected);
            assert_eq!(
                parse_correction_timestamp(expected, &TimeZone::UTC, None),
                Ok(instant)
            );
        }
    }

    #[test]
    fn the_supported_limits_render_in_every_offset() {
        assert_eq!(local_time(Timestamp::MIN, &fixed(-1)), "-9999-01-02 01:59");
        assert_eq!(local_time(Timestamp::MAX, &fixed(1)), "9999-12-30 22:00");
        assert_eq!(
            local_time(Timestamp::MAX, &TimeZone::get("Asia/Tokyo").unwrap()),
            "9999-12-31 07:00"
        );
    }

    #[test]
    fn local_times_use_the_offset_valid_at_each_instant() {
        // Berlin moves from UTC+01:00 to UTC+02:00 at 2026-03-29T01:00:00Z.
        let berlin = TimeZone::get("Europe/Berlin").unwrap();
        let switch = 1_774_746_000;
        assert_eq!(local_time(at(switch - 1), &berlin), "2026-03-29 01:59");
        assert_eq!(local_time(at(switch), &berlin), "2026-03-29 03:00");
    }
}

#[cfg(test)]
mod timezone_tests {
    use super::*;

    fn zone(name: &str) -> TimeZone {
        TimeZone::get(name).unwrap()
    }

    #[test]
    fn timezone_resolution_accepts_common_tz_forms_and_reports_the_utc_fallback() {
        for (value, expected) in [
            ("UTC", TimeZone::UTC),
            (":UTC", TimeZone::UTC),
            ("/usr/share/zoneinfo/Europe/London", zone("Europe/London")),
            (
                "../usr/share/zoneinfo/posix/Europe/London",
                zone("Europe/London"),
            ),
            (":/etc/zoneinfo/Europe/London", zone("Europe/London")),
            ("../etc/zoneinfo/Europe/London", zone("Europe/London")),
            (
                "/usr/share/zoneinfo/right/Europe/London",
                zone("Europe/London"),
            ),
        ] {
            assert_eq!(parse_timezone_name(value), Some(expected));
        }
        assert_eq!(
            resolve_timezone(
                Some(":/etc/zoneinfo/America/Phoenix"),
                Some("America/Denver")
            ),
            (zone("America/Phoenix"), None),
            "a valid environment override wins over the OS timezone"
        );
        assert_eq!(
            resolve_timezone(Some("not a timezone"), Some("Europe/Paris")),
            (zone("Europe/Paris"), None)
        );
        assert_eq!(
            resolve_timezone(Some("europe/london"), Some("utc")),
            (
                TimeZone::UTC,
                Some("Could not detect an IANA timezone; using UTC for this session.")
            ),
            "names match their letter case"
        );
        assert_eq!(
            resolve_timezone(Some("not a timezone"), Some("also invalid")),
            (
                TimeZone::UTC,
                Some("Could not detect an IANA timezone; using UTC for this session.")
            )
        );
    }
}

#[cfg(test)]
mod correction_tests {
    use super::*;
    use crate::test_support::at;
    use jiff::tz::Offset;

    fn fixed(seconds: i32) -> TimeZone {
        TimeZone::fixed(Offset::from_seconds(seconds).unwrap())
    }

    fn berlin() -> TimeZone {
        TimeZone::get("Europe/Berlin").unwrap()
    }

    /// Berlin's clocks go back from 03:00 CEST to 02:00 CET at this instant,
    /// 2026-10-25T01:00:00Z, so local 02:00 to 02:59 happens twice.
    const FALL_BACK: i64 = 1_792_890_000;

    #[test]
    fn timestamp_input_edits_and_moves_at_the_character_cursor() {
        let mut input = TimestampInput::new("123".to_owned());

        input.move_left();
        input.insert('9');
        assert_eq!(input.text(), "1293");
        assert_eq!(input.cursor(), 3);

        input.backspace();
        assert_eq!(input.text(), "123");
        assert_eq!(input.cursor(), 2);

        input.delete();
        assert_eq!(input.text(), "12");
        assert_eq!(input.cursor(), 2);

        input.move_left();
        assert_eq!(input.cursor(), 1);
        input.move_right();
        assert_eq!(input.cursor(), 2);
    }

    #[test]
    fn timestamp_input_removes_whole_characters_and_rejects_invalid_or_excess_input() {
        let mut input = TimestampInput::new("1🕒".to_owned());
        input.backspace();
        assert_eq!(input.text(), "1");
        input.insert('x');
        assert_eq!(input.text(), "1", "invalid timestamp text is ignored");
        for _ in 0..100 {
            input.insert('2');
        }
        assert_eq!(input.text().chars().count(), TimestampInput::MAX_LEN);
    }

    #[test]
    fn correction_parsing_requires_local_minute_format() {
        let timezone = fixed(2 * 3600);
        assert_eq!(
            parse_correction_timestamp("1970-01-01 02:00", &timezone, None).unwrap(),
            at(0)
        );
        for invalid in [
            "1970-01-01 00:00+02:00",
            "1970-01-01 00:00:01",
            "1970-01-01 00:00:00",
            "+9999-01-01 00:00",
            "10000-01-01 00:00",
            "-001-01-01 00:00",
            "-00001-01-01 00:00",
            "+010000-01-01 00:00",
            "1970-1-01 00:00",
            "1970-01-1 00:00",
            "1970-01-01 0:00",
            "1970-01-01 00:0",
            "1970-01-01  00:00",
            " 1970-01-01 00:00",
            "1970-01-01 00:00 ",
            "1970-01-01T00:00",
            "1970-02-29 00:00",
            "+10000-02-30 00:00",
            "1970-13-01 00:00",
            "1970-01-01 24:00",
            "1970-01-01 23:60",
            "1970/01/01 00:00",
            "1970-01-01",
            "",
            "not-a-timestamp",
        ] {
            assert_eq!(
                parse_correction_timestamp(invalid, &timezone, None),
                Err("Use YYYY-MM-DD HH:MM"),
                "{invalid:?}"
            );
        }
    }

    #[test]
    fn correction_parsing_follows_the_leap_years() {
        for leap_day in ["2000-02-29 00:00", "2004-02-29 00:00", "-0004-02-29 00:00"] {
            assert!(
                parse_correction_timestamp(leap_day, &TimeZone::UTC, None).is_ok(),
                "{leap_day}"
            );
        }
        for not_leap in ["1900-02-29 00:00", "2001-02-29 00:00", "-0001-02-29 00:00"] {
            assert_eq!(
                parse_correction_timestamp(not_leap, &TimeZone::UTC, None),
                Err("Use YYYY-MM-DD HH:MM"),
                "{not_leap}"
            );
        }
        for (text, error) in [
            ("+10000-02-29 00:00", OUTSIDE_EDITABLE_RANGE),
            ("+10100-02-29 00:00", "Use YYYY-MM-DD HH:MM"),
            ("+10400-02-29 00:00", OUTSIDE_EDITABLE_RANGE),
            ("+10001-02-29 00:00", "Use YYYY-MM-DD HH:MM"),
        ] {
            assert_eq!(
                parse_correction_timestamp(text, &TimeZone::UTC, None),
                Err(error),
                "{text}"
            );
        }
    }

    #[test]
    fn local_to_utc_range_overflow_is_not_reported_as_a_daylight_saving_gap() {
        for (text, offset) in [
            ("-262143-01-01 00:00", 60),
            ("+262142-12-31 23:59", -60),
            ("+10000-01-02 03:04", 0),
            ("-10000-01-02 03:04", 0),
            ("9999-12-31 00:00", 0),
            ("-9999-01-01 00:00", 0),
            ("-9999-01-02 02:00", 60),
        ] {
            assert_eq!(
                parse_correction_timestamp(text, &fixed(offset), None),
                Err(OUTSIDE_EDITABLE_RANGE),
                "{text}"
            );
        }
        assert_eq!(
            parse_correction_timestamp("9999-12-30 22:00", &TimeZone::UTC, None),
            Ok(Timestamp::MAX
                .checked_sub(SignedDuration::from_nanos(999_999_999))
                .unwrap())
        );
    }

    #[test]
    fn timestamp_input_accepts_every_year_shape_up_to_its_length_limit() {
        for timestamp in [
            "-0001-01-02 03:04",
            "0000-01-02 03:04",
            "9999-01-02 03:04",
            "+10000-01-02 03:04",
        ] {
            let mut input = TimestampInput::new(String::new());
            for character in timestamp.chars() {
                input.insert(character);
            }
            assert_eq!(input.text(), timestamp);
        }

        for longest in ["-262143-01-01 00:00", "+262142-12-31 23:59"] {
            assert_eq!(longest.chars().count(), TimestampInput::MAX_LEN);
            let mut input = TimestampInput::new(String::new());
            for character in longest.chars() {
                input.insert(character);
            }
            input.insert('0');
            assert_eq!(input.text(), longest);
        }
    }

    #[test]
    fn a_skipped_local_time_does_not_exist() {
        assert_eq!(
            parse_correction_timestamp("2026-03-29 02:30", &berlin(), None),
            Err("Local time does not exist")
        );
    }

    #[test]
    fn changed_ambiguous_input_uses_the_original_offset_or_is_rejected() {
        let mut input = TimestampInput::new("2026-10-25 01:00".to_owned());
        for _ in 0..input.text().chars().count() {
            input.backspace();
        }
        for character in "2026-10-25 02:30".chars() {
            input.insert(character);
        }

        // An original in summer time picks the first 02:30, one in winter
        // time the second. Berlin's local mean time before 1893 is neither.
        assert_eq!(
            resolve_correction_timestamp(&input, &berlin(), at(FALL_BACK - 7_200)).unwrap(),
            at(FALL_BACK - 1_800)
        );
        assert_eq!(
            resolve_correction_timestamp(&input, &berlin(), at(FALL_BACK + 86_400)).unwrap(),
            at(FALL_BACK + 1_800)
        );
        assert_eq!(
            resolve_correction_timestamp(&input, &berlin(), at(-2_500_000_000)),
            Err("Ambiguous local time")
        );
        assert_eq!(
            parse_correction_timestamp("2026-10-25 02:30", &berlin(), None),
            Err("Ambiguous local time")
        );
    }

    #[test]
    fn minute_and_hour_adjustments_reformat_in_the_configured_timezone() {
        let utc = fixed(0);
        let original = Timestamp::new(0, 123_456_000).unwrap();
        assert_eq!(
            adjusted_correction_timestamp(
                &TimestampInput::new("1970-01-01 00:00".to_owned()),
                SignedDuration::from_mins(5),
                &utc,
                original
            )
            .unwrap(),
            ("1970-01-01 00:05".to_owned(), at(300))
        );
        assert_eq!(
            adjusted_correction_timestamp(
                &TimestampInput::new("1970-01-01 00:00".to_owned()),
                SignedDuration::from_hours(-1),
                &utc,
                original
            )
            .unwrap(),
            ("1969-12-31 23:00".to_owned(), at(-3_600))
        );
        // Five minutes after 01:55 CET is 03:00 CEST.
        let spring_forward = 1_774_746_000;
        assert_eq!(
            adjusted_correction_timestamp(
                &TimestampInput::new("2026-03-29 01:55".to_owned()),
                SignedDuration::from_mins(5),
                &berlin(),
                at(spring_forward - 300)
            )
            .unwrap(),
            ("2026-03-29 03:00".to_owned(), at(spring_forward))
        );
    }

    #[test]
    fn adjustments_past_the_supported_instants_are_out_of_range() {
        let input = TimestampInput::new("9999-12-30 21:00".to_owned());
        assert_eq!(
            adjusted_correction_timestamp(
                &input,
                SignedDuration::from_hours(2),
                &TimeZone::UTC,
                at(0)
            ),
            Err("Timestamp is out of range")
        );
    }

    #[test]
    fn subminute_offset_transition_rejects_an_unrepresentable_absolute_adjustment() {
        // Monrovia kept UTC-00:44:30 until 1972-01-07T00:44:30Z, then UTC.
        let monrovia = TimeZone::get("Africa/Monrovia").unwrap();
        let switch = 63_593_070;
        assert_eq!(
            parse_correction_timestamp("1972-01-06 23:59", &monrovia, None),
            Ok(at(switch - 60)),
            "a local minute can map to nonzero UTC seconds",
        );

        let input = TimestampInput::new("1972-01-06 23:59".to_owned());
        assert_eq!(
            adjusted_correction_timestamp(
                &input,
                SignedDuration::from_mins(5),
                &monrovia,
                at(switch - 60),
            ),
            Err("Adjustment cannot be represented as a local minute")
        );
    }

    #[test]
    fn fallback_adjustment_keeps_the_resolved_occurrence_when_the_text_repeats() {
        let original_start = Timestamp::new(FALL_BACK - 1_770, 123_456_000).unwrap();
        let opening = correction_timestamp(original_start, &berlin());
        let mut input = TimestampInput::new(opening);
        let (text, instant) = adjusted_correction_timestamp(
            &input,
            SignedDuration::from_hours(1),
            &berlin(),
            original_start,
        )
        .unwrap();
        input.replace_with_adjustment(text, instant);

        assert_eq!(input.text(), "2026-10-25 02:30");
        assert_eq!(
            resolve_correction_timestamp(&input, &berlin(), original_start),
            Ok(at(FALL_BACK + 1_800))
        );
    }
}
