//! Daily note operations dispatched to the selected backend.

use chrono::{DateTime, Utc};
use tracker_application::ApplicationError;
use tracker_domain::{DailyNote, DailyNoteText, NoteDate, TaskId};

use crate::TrackerBackend;

impl TrackerBackend {
    /// Every note stored for the day, ordered by task ID.
    pub async fn daily_notes(
        &mut self,
        date: NoteDate,
    ) -> Result<Vec<DailyNote>, ApplicationError> {
        match self {
            Self::Local(application) => application.daily_notes(date),
            Self::Remote(application) => application.daily_notes(date).await,
        }
    }

    /// Stores, replaces or deletes the task's note for the day while the
    /// stored text still equals `expected`.
    pub async fn save_daily_note(
        &mut self,
        task_id: TaskId,
        date: NoteDate,
        expected: Option<&DailyNoteText>,
        text: Option<&DailyNoteText>,
        occurred_at: DateTime<Utc>,
    ) -> Result<Option<DailyNote>, ApplicationError> {
        match self {
            Self::Local(application) => {
                application.save_daily_note(task_id, date, expected, text, occurred_at)
            }
            Self::Remote(application) => {
                application
                    .save_daily_note(task_id, date, expected, text, occurred_at)
                    .await
            }
        }
    }
}
