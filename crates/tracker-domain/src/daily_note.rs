//! What the user worked on for one task on one calendar day.

use std::fmt;
use std::str::FromStr;

use chrono::NaiveDate;

use crate::ids::TaskId;

/// The local calendar day a daily note belongs to.
///
/// The client decides the day from its own clock and time zone; the core
/// never derives it from timestamps. The text form is `YYYY-MM-DD`.
#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
pub struct NoteDate(NaiveDate);

/// Why a note date was rejected.
#[derive(Debug, Clone, Copy, PartialEq, Eq, thiserror::Error)]
#[error("note date must be a calendar date in the form YYYY-MM-DD")]
pub struct NoteDateError;

impl NoteDate {
    /// Wraps a calendar date.
    pub fn new(date: NaiveDate) -> Self {
        Self(date)
    }
}

impl FromStr for NoteDate {
    type Err = NoteDateError;

    /// Accepts only the zero-padded `YYYY-MM-DD` form with a four-digit
    /// year, so each day has exactly one text form and one storage key.
    fn from_str(raw: &str) -> Result<Self, Self::Err> {
        let date = NaiveDate::parse_from_str(raw, "%Y-%m-%d").map_err(|_| NoteDateError)?;
        let date = Self(date);
        // Four-digit years only, so the key always has the ten-character form
        // that storage checks.
        if raw.len() == 10 && date.to_string() == raw {
            Ok(date)
        } else {
            Err(NoteDateError)
        }
    }
}

impl fmt::Display for NoteDate {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "{}", self.0.format("%Y-%m-%d"))
    }
}

/// The text of a daily note.
///
/// The text is trimmed, uses `\n` line endings, is not empty, contains no
/// control characters other than line breaks and tabs, and is at most
/// [`DailyNoteText::MAX_LEN`] Unicode scalar values long. Saving empty text
/// deletes a note, so empty text has no value of this type.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct DailyNoteText(String);

/// Why daily note text was rejected.
#[derive(Debug, Clone, Copy, PartialEq, Eq, thiserror::Error)]
pub enum DailyNoteTextError {
    /// The text is empty or only whitespace.
    #[error("daily note must not be empty")]
    Empty,
    /// The text contains a control character other than a line break or tab.
    #[error("daily note must not contain control characters")]
    Control,
    /// Stored or received text is not in the normalized form.
    #[error("daily note must be trimmed and use line feeds")]
    NotNormalized,
    /// The trimmed text is longer than [`DailyNoteText::MAX_LEN`] Unicode
    /// scalar values.
    #[error("daily note must be at most {} characters", DailyNoteText::MAX_LEN)]
    TooLong,
}

impl DailyNoteText {
    /// The maximum length, counted in Unicode scalar values after trimming.
    pub const MAX_LEN: usize = 2000;

    /// Normalizes line endings to `\n`, trims, and validates the text.
    pub fn new(raw: &str) -> Result<Self, DailyNoteTextError> {
        let normalized = raw.replace("\r\n", "\n").replace('\r', "\n");
        // Checked before trimming, because trimming also removes control
        // characters such as vertical tab, form feed and next line.
        if normalized
            .chars()
            .any(|character| character.is_control() && character != '\n' && character != '\t')
        {
            return Err(DailyNoteTextError::Control);
        }
        let trimmed = normalized.trim();
        if trimmed.is_empty() {
            return Err(DailyNoteTextError::Empty);
        }
        if trimmed.chars().count() > Self::MAX_LEN {
            return Err(DailyNoteTextError::TooLong);
        }
        Ok(Self(trimmed.to_owned()))
    }

    /// Rebuilds text that must already be in normalized form, such as text
    /// read from storage or from a server. Text that [`DailyNoteText::new`]
    /// would store differently is rejected like invalid text.
    pub fn from_normalized(raw: &str) -> Result<Self, DailyNoteTextError> {
        let text = Self::new(raw)?;
        if text.as_str() == raw {
            Ok(text)
        } else {
            Err(DailyNoteTextError::NotNormalized)
        }
    }

    /// Reads text that may be empty: empty or whitespace-only text means
    /// "no note".
    pub fn optional(raw: &str) -> Result<Option<Self>, DailyNoteTextError> {
        match Self::new(raw) {
            Ok(text) => Ok(Some(text)),
            Err(DailyNoteTextError::Empty) => Ok(None),
            Err(error) => Err(error),
        }
    }

    /// Returns the normalized text.
    pub fn as_str(&self) -> &str {
        &self.0
    }
}

/// What the user worked on for one task on one local calendar day.
///
/// A note is separate from the task's worklogs. Each task has at most one
/// note per day.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct DailyNote {
    task_id: TaskId,
    date: NoteDate,
    text: DailyNoteText,
}

impl DailyNote {
    /// Creates a note for the task and day.
    pub fn new(task_id: TaskId, date: NoteDate, text: DailyNoteText) -> Self {
        Self {
            task_id,
            date,
            text,
        }
    }

    /// Returns the task the note belongs to.
    pub fn task_id(&self) -> TaskId {
        self.task_id
    }

    /// Returns the day the note belongs to.
    pub fn date(&self) -> NoteDate {
        self.date
    }

    /// Returns the note text.
    pub fn text(&self) -> &DailyNoteText {
        &self.text
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn note_dates_accept_only_the_padded_iso_form() {
        let date: NoteDate = "2026-12-02".parse().unwrap();
        assert_eq!(date.to_string(), "2026-12-02");
        assert_eq!(
            NoteDate::new(NaiveDate::from_ymd_opt(2026, 12, 2).unwrap()),
            date
        );
        for raw in [
            "2026-12-2",
            "2026-2-02",
            "02-12-2026",
            "2026-02-30",
            "2026-12-02T00:00:00",
            " 2026-12-02",
            "",
            "+10000-01-01",
            "-0001-06-01",
        ] {
            assert_eq!(raw.parse::<NoteDate>(), Err(NoteDateError), "{raw:?}");
        }
    }

    /// A date built from a calendar value shows the same text as chrono:
    /// four year digits, with a sign before year 0.
    #[test]
    fn note_dates_show_four_digit_years_with_a_sign_before_year_zero() {
        for (year, text) in [(2026, "2026-12-02"), (0, "0000-12-02"), (-1, "-0001-12-02")] {
            let date = NoteDate::new(NaiveDate::from_ymd_opt(year, 12, 2).unwrap());
            assert_eq!(date.to_string(), text);
        }
    }

    #[test]
    fn note_dates_order_by_day() {
        let earlier: NoteDate = "2026-11-30".parse().unwrap();
        let later: NoteDate = "2026-12-01".parse().unwrap();
        assert!(earlier < later);
    }

    #[test]
    fn note_text_is_trimmed_and_uses_line_feeds() {
        let text = DailyNoteText::new("  Fixed tests\r\nWrote docs\rShipped\t \n").unwrap();
        assert_eq!(text.as_str(), "Fixed tests\nWrote docs\nShipped");
    }

    #[test]
    fn note_text_keeps_inner_tabs_and_line_breaks() {
        let text = DailyNoteText::new("a\tb\n\nc").unwrap();
        assert_eq!(text.as_str(), "a\tb\n\nc");
    }

    #[test]
    fn empty_note_text_is_rejected_but_optional_text_reads_it_as_no_note() {
        assert_eq!(
            DailyNoteText::new(" \r\n\t"),
            Err(DailyNoteTextError::Empty)
        );
        assert_eq!(DailyNoteText::optional(" \n"), Ok(None));
        assert_eq!(
            DailyNoteText::optional(" Review "),
            Ok(Some(DailyNoteText::new("Review").unwrap()))
        );
        assert_eq!(
            DailyNoteText::optional("a\u{7}b"),
            Err(DailyNoteTextError::Control)
        );
    }

    #[test]
    fn normalized_text_is_accepted_only_in_its_stored_form() {
        assert_eq!(
            DailyNoteText::from_normalized("a\nb"),
            Ok(DailyNoteText::new("a\nb").unwrap())
        );
        for raw in [" a", "a\r\nb", "a\rb"] {
            assert_eq!(
                DailyNoteText::from_normalized(raw),
                Err(DailyNoteTextError::NotNormalized),
                "{raw:?}"
            );
        }
        assert_eq!(
            DailyNoteText::from_normalized(""),
            Err(DailyNoteTextError::Empty)
        );
        assert_eq!(
            DailyNoteTextError::NotNormalized.to_string(),
            "daily note must be trimmed and use line feeds"
        );
    }

    #[test]
    fn note_text_rejects_other_control_characters() {
        for raw in [
            "a\u{1b}b", "a\u{7f}b", "a\u{85}b", "a\u{0}b", "x\u{b}", "\u{c}x", "\u{85}x", "\u{b}",
        ] {
            assert_eq!(
                DailyNoteText::new(raw),
                Err(DailyNoteTextError::Control),
                "{raw:?}"
            );
        }
    }

    #[test]
    fn note_text_length_counts_unicode_scalars_after_trimming() {
        let limit = "é".repeat(DailyNoteText::MAX_LEN);
        assert!(DailyNoteText::new(&format!("  {limit}  ")).is_ok());
        assert_eq!(
            DailyNoteText::new(&format!("{limit}x")),
            Err(DailyNoteTextError::TooLong)
        );
        // One family emoji is five scalars: three people joined by two
        // zero-width joiners.
        let family = "👨\u{200d}👩\u{200d}👧";
        assert_eq!(family.chars().count(), 5);
        let at_limit = family.repeat(DailyNoteText::MAX_LEN / 5);
        assert!(DailyNoteText::new(&at_limit).is_ok());
        assert_eq!(
            DailyNoteText::new(&format!("{at_limit}x")),
            Err(DailyNoteTextError::TooLong)
        );
    }

    #[test]
    fn note_text_errors_describe_the_rule() {
        assert_eq!(
            DailyNoteTextError::Empty.to_string(),
            "daily note must not be empty"
        );
        assert_eq!(
            DailyNoteTextError::Control.to_string(),
            "daily note must not contain control characters"
        );
        assert_eq!(
            DailyNoteTextError::TooLong.to_string(),
            "daily note must be at most 2000 characters"
        );
        assert_eq!(
            NoteDateError.to_string(),
            "note date must be a calendar date in the form YYYY-MM-DD"
        );
    }

    #[test]
    fn daily_notes_expose_their_parts() {
        let task_id = TaskId::generate();
        let date: NoteDate = "2026-12-02".parse().unwrap();
        let text = DailyNoteText::new("Review").unwrap();
        let note = DailyNote::new(task_id, date, text.clone());
        assert_eq!(note.task_id(), task_id);
        assert_eq!(note.date(), date);
        assert_eq!(note.text(), &text);
    }
}
