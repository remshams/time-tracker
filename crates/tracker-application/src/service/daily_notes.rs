//! Daily note queries and commands.

use chrono::{DateTime, Utc};
use tracker_domain::{DailyNote, DailyNoteText, NoteDate, TaskId};

use super::{TrackerApplication, canonical_timestamp};
use crate::{ApplicationError, TrackerRepository};

impl<R: TrackerRepository> TrackerApplication<R> {
    /// Every note stored for the day, ordered by task identifier.
    ///
    /// Notes are not cached, so each call reads the repository.
    pub fn daily_notes(&self, date: NoteDate) -> Result<Vec<DailyNote>, ApplicationError> {
        Ok(self.repository.daily_notes(date)?)
    }

    /// Stores, replaces or deletes the task's note for the day.
    ///
    /// `expected` is the note text the user saw, or `None` when they saw no
    /// note. The write fails with a daily-note-changed failure when the
    /// stored text differs. `text` of `None` deletes the note. Returns the
    /// note as stored afterwards.
    pub fn save_daily_note(
        &mut self,
        task_id: TaskId,
        date: NoteDate,
        expected: Option<&DailyNoteText>,
        text: Option<&DailyNoteText>,
        occurred_at: DateTime<Utc>,
    ) -> Result<Option<DailyNote>, ApplicationError> {
        Ok(self.repository.compare_and_set_daily_note(
            task_id,
            date,
            expected,
            text,
            canonical_timestamp(occurred_at),
        )?)
    }
}
