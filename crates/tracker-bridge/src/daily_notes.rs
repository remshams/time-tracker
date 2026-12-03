use std::ffi::c_char;

use serde::Serialize;
use tracker_domain::{DailyNote, DailyNoteText, NoteDate, TaskId};

use crate::Bridge;
use crate::backend::BridgeError;
use crate::ffi::{read_optional_text, read_text, with_bridge};

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct DailyNoteJson {
    task_id: String,
    date: String,
    text: Option<String>,
}

impl DailyNoteJson {
    fn stored(note: &DailyNote) -> Self {
        Self {
            task_id: note.task_id().to_string(),
            date: note.date().to_string(),
            text: Some(note.text().as_str().to_owned()),
        }
    }
}

/// Reads optional note text. Null and whitespace-only text mean no note.
///
/// # Safety
/// A non-null `value` must point to a live, NUL-terminated C string.
unsafe fn read_note_text(
    value: *const c_char,
    message: &str,
) -> Result<Option<DailyNoteText>, BridgeError> {
    // SAFETY: The caller supplies a valid C string or null.
    let raw = unsafe { read_optional_text::<String>(value, message) }?;
    raw.map_or(Ok(None), |raw| {
        DailyNoteText::optional(&raw).map_err(|error| BridgeError::from(error.to_string()))
    })
}

/// Returns every note stored for `date` (`YYYY-MM-DD`), ordered by task ID.
///
/// # Safety
/// `bridge` must be live and uniquely accessed. `date` must be null or a
/// valid C string. Free the result with `tt_bridge_string_free`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tt_bridge_daily_notes(
    bridge: *mut Bridge,
    date: *const c_char,
) -> *mut c_char {
    // SAFETY: The caller supplies exclusive access to a live bridge or null,
    // and a valid C string or null.
    unsafe {
        with_bridge(bridge, |bridge| {
            let date: NoteDate = read_text(date, "Invalid note date")?;
            let notes = bridge.application.daily_notes(date)?;
            Ok(notes.iter().map(DailyNoteJson::stored).collect::<Vec<_>>())
        })
    }
}

/// Stores `text` as the task's note for `date`, only while the stored text
/// equals `expected_text`. A null or blank `expected_text` expects no note,
/// and a null or blank `text` deletes the note. The result carries the note
/// as stored, with a null `text` after a delete.
///
/// # Safety
/// `bridge` must be live and uniquely accessed. Strings must be null or valid
/// C strings. Free the result with `tt_bridge_string_free`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tt_bridge_save_daily_note_at(
    bridge: *mut Bridge,
    task_id: *const c_char,
    date: *const c_char,
    expected_text: *const c_char,
    text: *const c_char,
    occurred_at: *const c_char,
) -> *mut c_char {
    // SAFETY: The caller supplies exclusive access to a live bridge or null,
    // and valid C strings or null for all inputs.
    unsafe {
        with_bridge(bridge, |bridge| {
            let task_id: TaskId = read_text(task_id, "Invalid task ID")?;
            let date: NoteDate = read_text(date, "Invalid note date")?;
            let expected = read_note_text(expected_text, "Invalid reviewed note")?;
            let text = read_note_text(text, "Invalid note")?;
            let occurred_at = read_text(occurred_at, "Invalid note timestamp")?;
            let note = bridge.application.save_daily_note(
                task_id,
                date,
                expected.as_ref(),
                text.as_ref(),
                occurred_at,
            )?;
            Ok(note.as_ref().map_or_else(
                || DailyNoteJson {
                    task_id: task_id.to_string(),
                    date: date.to_string(),
                    text: None,
                },
                DailyNoteJson::stored,
            ))
        })
    }
}
