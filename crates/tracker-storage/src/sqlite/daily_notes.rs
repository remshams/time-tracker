//! Daily note reads and reviewed writes.

use chrono::{DateTime, Utc};
use rusqlite::{OptionalExtension, Transaction, TransactionBehavior};
use tracker_application::timestamps::canonical_timestamp;
use tracker_domain::{DailyNote, DailyNoteText, NoteDate, TaskId};

use super::SqliteRepository;
use super::mapping::{task_id_from_stored, timestamp_to_us};
use super::tasks::task_by_id_on;
use crate::{StorageError, error};

/// Rebuilds stored note text, rejecting text that the domain would store
/// differently.
fn note_text_from_stored(stored: String) -> Result<DailyNoteText, StorageError> {
    match DailyNoteText::new(&stored) {
        Ok(text) if text.as_str() == stored => Ok(text),
        _ => Err(StorageError::CorruptData("daily note text")),
    }
}

impl SqliteRepository {
    /// Reads every note stored for the day, ordered by task identifier.
    pub fn daily_notes(&self, date: NoteDate) -> Result<Vec<DailyNote>, StorageError> {
        let mut statement = self.conn.prepare(
            "SELECT task_id, text FROM daily_notes WHERE note_date = ?1 ORDER BY task_id",
        )?;
        let rows = statement.query_map([date.to_string()], |row| {
            Ok((row.get::<_, String>(0)?, row.get::<_, String>(1)?))
        })?;
        rows.map(|row| {
            let (task_id, text) = row?;
            Ok(DailyNote::new(
                task_id_from_stored(&task_id)?,
                date,
                note_text_from_stored(text)?,
            ))
        })
        .collect()
    }

    /// Writes or deletes the task's note for the day under the write lock,
    /// only while the stored text equals `expected`. Writing the stored text
    /// again leaves the row and its timestamp unchanged.
    pub fn compare_and_set_daily_note(
        &self,
        task_id: TaskId,
        date: NoteDate,
        expected: Option<&DailyNoteText>,
        text: Option<&DailyNoteText>,
        occurred_at: DateTime<Utc>,
    ) -> Result<Option<DailyNote>, StorageError> {
        let transaction = Transaction::new_unchecked(&self.conn, TransactionBehavior::Immediate)?;
        if task_by_id_on(&transaction, task_id)?.is_none() {
            return Err(StorageError::TaskNotFound { id: task_id });
        }
        let key = (task_id.to_string(), date.to_string());
        let stored = transaction
            .query_row(
                "SELECT text FROM daily_notes WHERE task_id = ?1 AND note_date = ?2",
                rusqlite::params![key.0, key.1],
                |row| row.get::<_, String>(0),
            )
            .optional()?
            .map(note_text_from_stored)
            .transpose()?;
        if stored.as_ref() != expected {
            return Err(StorageError::DailyNoteChanged { task_id, date });
        }
        if stored.as_ref() != text {
            match text {
                Some(text) => transaction.execute(
                    "INSERT INTO daily_notes (task_id, note_date, text, updated_at_us)
                     VALUES (?1, ?2, ?3, ?4)
                     ON CONFLICT (task_id, note_date)
                     DO UPDATE SET text = excluded.text, updated_at_us = excluded.updated_at_us",
                    rusqlite::params![
                        key.0,
                        key.1,
                        text.as_str(),
                        timestamp_to_us(canonical_timestamp(occurred_at)),
                    ],
                ),
                None => transaction.execute(
                    "DELETE FROM daily_notes WHERE task_id = ?1 AND note_date = ?2",
                    rusqlite::params![key.0, key.1],
                ),
            }
            .map_err(error::classify_write_error)?;
        }
        transaction.commit()?;
        Ok(text.map(|text| DailyNote::new(task_id, date, text.clone())))
    }
}
