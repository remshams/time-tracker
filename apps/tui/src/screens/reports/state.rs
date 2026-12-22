use jiff::civil::Date;
use jiff::tz::TimeZone;
use jiff::{SignedDuration, Span, Timestamp};
use tracker_application::ReportTotals;
use tracker_application::calendar_reports::{self, CalendarPreset};
use tracker_domain::TaskId;
use tracker_domain::calendar::{format_date, parse_date};

/// Confirmed report totals with labels resolved independently of their durations.
#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) struct ReportPresentation {
    pub(crate) rows: Vec<ReportPresentationRow>,
    pub(crate) total: SignedDuration,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) struct ReportPresentationRow {
    pub(crate) task_id: TaskId,
    pub(crate) task_name: Option<String>,
    pub(crate) duration: SignedDuration,
}

impl From<ReportTotals> for ReportPresentation {
    fn from(totals: ReportTotals) -> Self {
        Self {
            rows: totals
                .rows
                .into_iter()
                .map(|row| ReportPresentationRow {
                    task_id: row.task.id(),
                    task_name: Some(row.task.name().to_string()),
                    duration: row.duration,
                })
                .collect(),
            total: totals.total,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ReportPreset {
    Today,
    Yesterday,
    Week,
    Month,
    Year,
    Custom,
}

impl ReportPreset {
    pub const ALL: [Self; 6] = [
        Self::Today,
        Self::Yesterday,
        Self::Week,
        Self::Month,
        Self::Year,
        Self::Custom,
    ];

    pub fn label(self) -> &'static str {
        match self {
            Self::Today => "Today",
            Self::Yesterday => "Yesterday",
            Self::Week => "Week",
            Self::Month => "Month",
            Self::Year => "Year",
            Self::Custom => "Custom",
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum ReportMode {
    Normal,
    Custom {
        from: String,
        to: String,
        focus_to: bool,
    },
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ReportFocus {
    TopTabs,
    Presets,
    Rows,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum DateShift {
    PreviousDay,
    NextDay,
    PreviousMonth,
    NextMonth,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ReportState {
    pub(crate) preset: ReportPreset,
    pub(crate) from: Date,
    pub(crate) to: Date,
    pub(crate) mode: ReportMode,
    pub(crate) focus: ReportFocus,
    pub(crate) preset_cursor: usize,
    pub(crate) totals: Option<ReportPresentation>,
    pub(crate) selected: Option<TaskId>,
    pub(crate) g_prefix: bool,
    pub(crate) follow_calendar: bool,
    pub(crate) calendar_today: Date,
    pub(crate) report_error: bool,
    pub(crate) last_refresh_second: Option<i64>,
}

impl ReportState {
    pub(crate) fn new(now: Timestamp, timezone: &TimeZone) -> Self {
        let today = timezone.to_datetime(now).date();
        Self {
            preset: ReportPreset::Today,
            from: today,
            to: today,
            mode: ReportMode::Normal,
            focus: ReportFocus::TopTabs,
            preset_cursor: 0,
            totals: None,
            selected: None,
            g_prefix: false,
            follow_calendar: true,
            calendar_today: today,
            report_error: false,
            last_refresh_second: None,
        }
    }

    pub(crate) fn range(&self, timezone: &TimeZone) -> Option<(Timestamp, Timestamp)> {
        calendar_reports::inclusive_range(timezone, self.from, self.to).ok()
    }

    pub(crate) fn selected_index(&self) -> Option<usize> {
        let id = self.selected?;
        self.totals
            .as_ref()?
            .rows
            .iter()
            .position(|row| row.task_id == id)
    }

    pub(crate) fn select_index(&mut self, index: usize) {
        self.selected = self
            .totals
            .as_ref()
            .and_then(|totals| totals.rows.get(index))
            .map(|row| row.task_id);
    }

    pub(crate) fn set_totals(&mut self, totals: impl Into<ReportPresentation>) {
        let totals = totals.into();
        if totals.rows.is_empty() && self.focus == ReportFocus::Rows {
            self.focus = ReportFocus::Presets;
        }
        let previous = self.selected;
        self.selected = previous
            .filter(|id| totals.rows.iter().any(|row| row.task_id == *id))
            .or_else(|| totals.rows.first().map(|row| row.task_id));
        self.totals = Some(totals);
        self.report_error = false;
    }

    pub(crate) fn clear_totals(&mut self) {
        self.totals = None;
        self.selected = None;
        if self.focus == ReportFocus::Rows {
            self.focus = ReportFocus::Presets;
        }
    }

    /// Names the shown period after its preset, or "Day" for a single day
    /// that is neither today nor yesterday.
    pub(crate) fn period_label(&self) -> &'static str {
        self.highlighted_preset().map_or("Day", ReportPreset::label)
    }

    /// Returns the preset that matches the shown period. A single day is
    /// matched against the calendar day, so stepping from today to yesterday
    /// moves the highlight, and any earlier or later day matches no preset.
    pub(crate) fn highlighted_preset(&self) -> Option<ReportPreset> {
        if !matches!(self.preset, ReportPreset::Today | ReportPreset::Yesterday) {
            return Some(self.preset);
        }
        if self.from == self.calendar_today {
            Some(ReportPreset::Today)
        } else if self.calendar_today.yesterday().ok() == Some(self.from) {
            Some(ReportPreset::Yesterday)
        } else {
            None
        }
    }

    pub(crate) fn choose(&mut self, preset: ReportPreset, today: Date) -> bool {
        if preset == ReportPreset::Custom {
            self.mode = ReportMode::Custom {
                from: format_date(self.from),
                to: format_date(self.to),
                focus_to: false,
            };
            return false;
        }
        let Some((from, to)) = preset_dates(preset, today) else {
            return false;
        };
        self.preset = preset;
        self.from = from;
        self.to = to;
        self.follow_calendar = true;
        self.mode = ReportMode::Normal;
        true
    }

    pub(crate) fn step(&mut self, direction: i32) -> bool {
        let shifted = (|| -> Option<(Date, Date)> {
            match self.preset {
                ReportPreset::Today | ReportPreset::Yesterday => Some((
                    shift_days(self.from, direction as i64)?,
                    shift_days(self.to, direction as i64)?,
                )),
                ReportPreset::Week => Some((
                    shift_days(self.from, direction as i64 * 7)?,
                    shift_days(self.to, direction as i64 * 7)?,
                )),
                ReportPreset::Month => {
                    let from = shift_months(self.from, direction.is_negative())?;
                    let to = shift_months(from, false)?.yesterday().ok()?;
                    Some((from, to))
                }
                ReportPreset::Year => {
                    let year = self
                        .from
                        .year()
                        .checked_add(i16::try_from(direction).ok()?)?;
                    let from = Date::new(year, 1, 1).ok()?;
                    let to = Date::new(year, 12, 31).ok()?;
                    Some((from, to))
                }
                ReportPreset::Custom => {
                    let days =
                        i64::from(self.from.until(self.to).ok()?.get_days()).checked_add(1)?;
                    Some((
                        shift_days(self.from, direction as i64 * days)?,
                        shift_days(self.to, direction as i64 * days)?,
                    ))
                }
            }
        })();
        if let Some((from, to)) = shifted {
            self.from = from;
            self.to = to;
            self.follow_calendar = false;
            true
        } else {
            false
        }
    }

    pub(crate) fn apply_custom(&mut self) -> Result<(), &'static str> {
        let ReportMode::Custom { from, to, .. } = &self.mode else {
            return Err("Custom dates are not open");
        };
        let from = parse_date(from).ok_or("From must be YYYY-MM-DD")?;
        let to = parse_date(to).ok_or("To must be YYYY-MM-DD")?;
        if from > to {
            return Err("From must be on or before To");
        }
        if to.tomorrow().is_err() {
            return Err("To is outside the supported date range");
        }
        self.from = from;
        self.to = to;
        self.preset = ReportPreset::Custom;
        self.follow_calendar = false;
        self.mode = ReportMode::Normal;
        Ok(())
    }

    pub(crate) fn shift_custom_date(&mut self, shift: DateShift) -> bool {
        let ReportMode::Custom { from, to, focus_to } = &mut self.mode else {
            return false;
        };
        let field = if *focus_to { to } else { from };
        let Some(date) = parse_date(field) else {
            return false;
        };
        let shifted = match shift {
            DateShift::PreviousDay => date.yesterday().ok(),
            DateShift::NextDay => date.tomorrow().ok(),
            DateShift::PreviousMonth => shift_months(date, true),
            DateShift::NextMonth => shift_months(date, false),
        };
        let Some(shifted) = shifted else {
            return false;
        };
        let text = format_date(shifted);
        if text.len() != 10 {
            return false;
        }
        *field = text;
        true
    }

    pub(crate) fn follow_calendar_date(&mut self, today: Date) {
        self.calendar_today = today;
        if self.follow_calendar
            && let Some((from, to)) = preset_dates(self.preset, today)
        {
            self.from = from;
            self.to = to;
        }
    }
}

fn shift_days(date: Date, days: i64) -> Option<Date> {
    date.checked_add(Span::new().try_days(days).ok()?).ok()
}

fn shift_months(date: Date, backwards: bool) -> Option<Date> {
    let months = if backwards { -1 } else { 1 };
    date.checked_add(Span::new().months(months)).ok()
}

fn preset_dates(preset: ReportPreset, today: Date) -> Option<(Date, Date)> {
    let preset = match preset {
        ReportPreset::Today => CalendarPreset::Today,
        ReportPreset::Yesterday => CalendarPreset::Yesterday,
        ReportPreset::Week => CalendarPreset::Week,
        ReportPreset::Month => CalendarPreset::Month,
        ReportPreset::Year => CalendarPreset::Year,
        ReportPreset::Custom => return None,
    };
    calendar_reports::preset_dates(preset, today)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::test_support::{at, task};
    use jiff::SignedDuration;
    use tracker_application::ReportRow;

    #[test]
    fn calendar_following_resets_a_shifted_start() {
        let now = at(1_774_896_000);
        let mut state = ReportState::new(now, &TimeZone::UTC);
        let today = state.from;
        state.from = today.yesterday().ok().unwrap();

        state.follow_calendar_date(today);

        assert_eq!(state.from, today);
        assert_eq!(state.to, today);
    }

    #[test]
    fn calendar_following_resets_a_shifted_end() {
        let now = at(1_774_896_000);
        let mut state = ReportState::new(now, &TimeZone::UTC);
        let today = state.from;
        state.to = today.tomorrow().ok().unwrap();

        state.follow_calendar_date(today);

        assert_eq!(state.from, today);
        assert_eq!(state.to, today);
    }

    #[test]
    fn berlin_day_boundaries_follow_both_dst_changes() {
        let spring = jiff::civil::date(2026, 3, 29);
        let autumn = jiff::civil::date(2026, 10, 25);
        for (day, hours) in [(spring, 23), (autumn, 25)] {
            let state = ReportState {
                from: day,
                to: day,
                ..ReportState::new(Timestamp::now(), &TimeZone::get("Europe/Berlin").unwrap())
            };
            let (start, end) = state
                .range(&TimeZone::get("Europe/Berlin").unwrap())
                .unwrap();
            assert_eq!((end - start).as_hours(), hours);
        }
    }

    #[test]
    fn custom_dates_require_valid_ordered_calendar_days() {
        let mut state = ReportState::new(Timestamp::now(), &TimeZone::UTC);
        state.mode = ReportMode::Custom {
            from: "2026-02-30".into(),
            to: "2026-03-01".into(),
            focus_to: false,
        };
        assert_eq!(state.apply_custom(), Err("From must be YYYY-MM-DD"));
        state.mode = ReportMode::Custom {
            from: "2026-03-02".into(),
            to: "2026-03-01".into(),
            focus_to: false,
        };
        assert_eq!(state.apply_custom(), Err("From must be on or before To"));
        state.mode = ReportMode::Custom {
            from: "2026-03-01".into(),
            to: "2026-03-01".into(),
            focus_to: false,
        };
        assert_eq!(state.apply_custom(), Ok(()));
        assert_eq!(state.from, state.to);
    }

    /// Custom dates read like chrono's `%Y-%m-%d`: a month or day may have
    /// one digit, a short year counts from year 0, a year before year 0 has
    /// a sign, and whitespace may stand before a number but not after it.
    #[test]
    fn custom_dates_accept_short_fields_and_signed_years() {
        let mut state = ReportState::new(Timestamp::now(), &TimeZone::UTC);
        for (from, to, expected_from, expected_to) in [
            ("2026-3-1", "2026-03-2", "2026-03-01", "2026-03-02"),
            ("26-03-01", "026-03-01", "0026-03-01", "0026-03-01"),
            ("-0001-03-01", "+2026-03-01", "-0001-03-01", "2026-03-01"),
            (" 2026-03-01", "2026- 3-\t2", "2026-03-01", "2026-03-02"),
        ] {
            state.mode = ReportMode::Custom {
                from: from.into(),
                to: to.into(),
                focus_to: false,
            };
            assert_eq!(state.apply_custom(), Ok(()), "{from} {to}");
            assert_eq!(format_date(state.from), expected_from);
            assert_eq!(format_date(state.to), expected_to);
        }
        for from in [
            "02026-03-01",
            "2026-003-01",
            "2026-03-01 ",
            "2026 -03-01",
            "2026/03/01",
            "",
        ] {
            state.mode = ReportMode::Custom {
                from: from.into(),
                to: "2026-03-01".into(),
                focus_to: false,
            };
            assert_eq!(
                state.apply_custom(),
                Err("From must be YYYY-MM-DD"),
                "{from:?}"
            );
        }
    }

    #[test]
    fn custom_date_keys_edit_the_focused_field_across_month_boundaries() {
        let mut state = ReportState::new(Timestamp::now(), &TimeZone::UTC);
        state.mode = ReportMode::Custom {
            from: "2024-01-31".into(),
            to: "2024-02-29".into(),
            focus_to: false,
        };
        assert!(state.shift_custom_date(DateShift::NextDay));
        assert!(matches!(&state.mode, ReportMode::Custom { from, .. } if from == "2024-02-01"));
        assert!(state.shift_custom_date(DateShift::PreviousDay));
        assert!(state.shift_custom_date(DateShift::NextMonth));
        assert!(matches!(&state.mode, ReportMode::Custom { from, .. } if from == "2024-02-29"));
        if let ReportMode::Custom { focus_to, .. } = &mut state.mode {
            *focus_to = true;
        }
        assert!(state.shift_custom_date(DateShift::PreviousMonth));
        assert!(
            matches!(&state.mode, ReportMode::Custom { from, to, .. } if from == "2024-02-29" && to == "2024-01-29")
        );
        if let ReportMode::Custom { to, .. } = &mut state.mode {
            *to = "2024-01-".into();
        }
        assert!(!state.shift_custom_date(DateShift::NextDay));
        assert!(matches!(&state.mode, ReportMode::Custom { to, .. } if to == "2024-01-"));
    }

    #[test]
    fn week_starts_monday_and_today_uses_local_date() {
        let now = "2026-03-29T22:30:00Z".parse::<jiff::Timestamp>().unwrap();
        let mut state = ReportState::new(now, &TimeZone::get("Europe/Berlin").unwrap());
        assert_eq!(state.from.to_string(), "2026-03-30");
        state.choose(ReportPreset::Week, state.from);
        assert_eq!(state.from.to_string(), "2026-03-30");
        assert_eq!(state.to.to_string(), "2026-04-05");
        assert_eq!(
            tracker_protocol::timestamp::format_with_offset(
                state
                    .range(&TimeZone::get("Europe/Berlin").unwrap())
                    .unwrap()
                    .1
            ),
            "2026-04-05T22:00:00+00:00"
        );
        assert!(state.step(-1));
        assert_eq!(state.from.to_string(), "2026-03-23");
        assert_eq!(state.to.to_string(), "2026-03-29");
        assert!(state.step(1));
        assert_eq!(state.from.to_string(), "2026-03-30");
    }

    #[test]
    fn refreshed_totals_keep_a_matching_selection_and_fall_back_when_it_disappears() {
        let first = task(1, "first");
        let second = task(2, "second");
        let report = |rows: Vec<_>| ReportTotals {
            total: SignedDuration::from_secs(rows.len() as i64),
            rows,
        };
        let row = |task| ReportRow {
            task,
            duration: SignedDuration::from_secs(1),
        };
        let mut state = ReportState::new(Timestamp::now(), &TimeZone::UTC);
        state.set_totals(report(vec![row(first.clone()), row(second.clone())]));
        state.select_index(1);
        state.set_totals(report(vec![row(second.clone()), row(first.clone())]));
        assert_eq!(state.selected, Some(second.id()));
        state.set_totals(report(vec![row(first.clone())]));
        assert_eq!(state.selected, Some(first.id()));
    }

    #[test]
    fn losing_all_report_rows_returns_focus_to_presets() {
        let mut state = ReportState::new(Timestamp::now(), &TimeZone::UTC);
        state.set_totals(ReportTotals {
            rows: vec![ReportRow {
                task: task(1, "tracked"),
                duration: SignedDuration::from_mins(1),
            }],
            total: SignedDuration::from_mins(1),
        });
        state.focus = ReportFocus::Rows;
        state.set_totals(ReportTotals {
            rows: Vec::new(),
            total: SignedDuration::ZERO,
        });
        assert_eq!(state.focus, ReportFocus::Presets);
        state.focus = ReportFocus::Rows;
        state.clear_totals();
        assert_eq!(state.focus, ReportFocus::Presets);
    }

    #[test]
    fn following_today_rolls_to_the_next_local_day() {
        let now = "2026-03-29T21:30:00Z".parse::<jiff::Timestamp>().unwrap();
        let mut state = ReportState::new(now, &TimeZone::get("Europe/Berlin").unwrap());
        assert_eq!(state.from.to_string(), "2026-03-29");
        state.follow_calendar_date(jiff::civil::date(2026, 3, 30));
        assert_eq!(state.from.to_string(), "2026-03-30");
    }

    #[test]
    fn stepped_days_use_truthful_labels_in_both_directions() {
        let today = jiff::civil::date(2026, 9, 25);
        let mut state = ReportState::new(
            TimeZone::UTC.to_timestamp(today.at(12, 0, 0, 0)).unwrap(),
            &TimeZone::UTC,
        );
        assert_eq!(state.period_label(), "Today");
        assert_eq!(state.highlighted_preset(), Some(ReportPreset::Today));
        assert!(state.step(-1));
        assert_eq!(state.period_label(), "Yesterday");
        assert_eq!(state.highlighted_preset(), Some(ReportPreset::Yesterday));
        assert!(state.step(-1));
        assert_eq!(state.period_label(), "Day");
        assert_eq!(state.highlighted_preset(), None);
        assert!(state.step(1));
        assert_eq!(state.period_label(), "Yesterday");
        assert!(state.step(1));
        assert_eq!(state.period_label(), "Today");
        assert!(state.step(1));
        assert_eq!(state.period_label(), "Day");
        assert_eq!(state.highlighted_preset(), None);

        let mut from_yesterday = ReportState::new(
            TimeZone::UTC.to_timestamp(today.at(12, 0, 0, 0)).unwrap(),
            &TimeZone::UTC,
        );
        assert!(from_yesterday.choose(ReportPreset::Yesterday, today));
        assert!(from_yesterday.step(1));
        assert_eq!(from_yesterday.period_label(), "Today");
        assert_eq!(
            from_yesterday.highlighted_preset(),
            Some(ReportPreset::Today)
        );
    }

    #[test]
    fn longer_periods_keep_their_preset_label_and_highlight_after_stepping() {
        let today = jiff::civil::date(2026, 9, 25);
        for preset in [ReportPreset::Week, ReportPreset::Month, ReportPreset::Year] {
            let mut state = ReportState::new(
                TimeZone::UTC.to_timestamp(today.at(12, 0, 0, 0)).unwrap(),
                &TimeZone::UTC,
            );
            assert!(state.choose(preset, today));
            assert!(state.step(-1));
            assert_eq!(state.period_label(), preset.label());
            assert_eq!(state.highlighted_preset(), Some(preset));
        }
    }

    #[test]
    fn calendar_presets_follow_week_month_and_year_rollovers_until_stepped() {
        let initial = jiff::civil::date(2026, 12, 31);
        for (preset, next_from, next_to) in [
            (ReportPreset::Week, "2026-12-28", "2027-01-03"),
            (ReportPreset::Month, "2027-01-01", "2027-01-31"),
            (ReportPreset::Year, "2027-01-01", "2027-12-31"),
        ] {
            let mut state = ReportState::new(
                TimeZone::UTC.to_timestamp(initial.at(12, 0, 0, 0)).unwrap(),
                &TimeZone::UTC,
            );
            assert!(state.choose(preset, initial));
            state.follow_calendar_date(jiff::civil::date(2027, 1, 1));
            assert_eq!(state.from.to_string(), next_from);
            assert_eq!(state.to.to_string(), next_to);
            assert!(state.step(-1));
            let stepped = state.from;
            state.follow_calendar_date(jiff::civil::date(2027, 2, 1));
            assert_eq!(state.from, stepped);
        }
    }

    #[test]
    fn stepped_months_preserve_calendar_boundaries() {
        let today = jiff::civil::date(2026, 3, 17);
        let mut state = ReportState::new(
            TimeZone::UTC.to_timestamp(today.at(12, 0, 0, 0)).unwrap(),
            &TimeZone::UTC,
        );
        assert!(state.choose(ReportPreset::Month, today));
        assert!(state.step(-1));
        assert_eq!(state.from.to_string(), "2026-02-01");
        assert_eq!(state.to.to_string(), "2026-02-28");
        assert!(state.step(1));
        assert_eq!(state.from.to_string(), "2026-03-01");
        assert_eq!(state.to.to_string(), "2026-03-31");
    }

    #[test]
    fn stepped_custom_ranges_move_by_their_inclusive_length() {
        let mut state = ReportState::new(Timestamp::now(), &TimeZone::UTC);
        state.mode = ReportMode::Custom {
            from: "2026-03-01".into(),
            to: "2026-03-03".into(),
            focus_to: false,
        };
        assert_eq!(state.apply_custom(), Ok(()));
        assert!(state.step(-1));
        assert_eq!(state.from.to_string(), "2026-02-26");
        assert_eq!(state.to.to_string(), "2026-02-28");
        assert!(state.step(1));
        assert_eq!(state.from.to_string(), "2026-03-01");
        assert_eq!(state.to.to_string(), "2026-03-03");
    }
}
