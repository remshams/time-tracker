use chrono::{DateTime, NaiveDate, Utc};
use serde_json::{Value, json};
use tracker_domain::{DailyNote, DailyNoteText, NoteDate, TaskId};

use crate::CliError;
use crate::args::{NoteDay, Notes};
use crate::backend::Backend;
use crate::timezone::default_timezone;

/// A note command whose date and text were already checked.
#[derive(Debug)]
pub(crate) enum Request {
    Get(NoteDate),
    Set {
        task_id: TaskId,
        date: NoteDate,
        text: Option<DailyNoteText>,
        expected: Option<Option<DailyNoteText>>,
    },
}

/// Resolves the day and rejects future days, invalid text and invalid
/// reviewed text before a backend is opened.
pub(crate) fn validate(command: Notes, now: DateTime<Utc>) -> Result<Request, CliError> {
    Ok(match command {
        Notes::Get { day } => Request::Get(NoteDate::new(local_date(&day, now).0)),
        Notes::Set {
            task_id,
            text,
            day,
            expected,
        } => Request::Set {
            task_id,
            date: writable_date(&day, now)?,
            text: note_text(&text)?,
            expected: expected.as_deref().map(note_text).transpose()?,
        },
    })
}

/// The requested day and today in the selected timezone.
fn local_date(day: &NoteDay, now: DateTime<Utc>) -> (NaiveDate, NaiveDate) {
    let today = now
        .with_timezone(&day.timezone.unwrap_or_else(default_timezone))
        .date_naive();
    (day.date.unwrap_or(today), today)
}

/// The requested day for a write, which must not lie in the future.
fn writable_date(day: &NoteDay, now: DateTime<Utc>) -> Result<NoteDate, CliError> {
    let (date, today) = local_date(day, now);
    if date > today {
        return Err(CliError::input("notes cannot be written for future days"));
    }
    Ok(NoteDate::new(date))
}

fn note_text(raw: &str) -> Result<Option<DailyNoteText>, CliError> {
    DailyNoteText::optional(raw).map_err(CliError::input)
}

fn note_json(note: &DailyNote) -> Value {
    json!({ "task_id": note.task_id().to_string(), "text": note.text().as_str() })
}

pub(crate) async fn execute(
    backend: &mut Backend,
    request: Request,
    now: DateTime<Utc>,
) -> Result<Value, CliError> {
    match request {
        Request::Get(date) => {
            let notes = backend.daily_notes(date).await?;
            Ok(json!({
                "date": date.to_string(),
                "notes": notes.iter().map(note_json).collect::<Vec<_>>(),
            }))
        }
        Request::Set {
            task_id,
            date,
            text,
            expected,
        } => {
            let expected = match expected {
                Some(expected) => expected,
                None => backend
                    .daily_notes(date)
                    .await?
                    .into_iter()
                    .find(|note| note.task_id() == task_id)
                    .map(|note| note.text().clone()),
            };
            let note = backend
                .save_daily_note(task_id, date, expected.as_ref(), text.as_ref(), now)
                .await?;
            Ok(json!({
                "task_id": task_id.to_string(),
                "date": date.to_string(),
                "text": note.as_ref().map(|note| note.text().as_str()),
            }))
        }
    }
}
