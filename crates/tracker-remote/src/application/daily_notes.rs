//! Daily note responses checked against the request that produced them.

use tracker_domain::{DailyNote, DailyNoteText, NoteDate, TaskId};
use tracker_protocol::{DailyNotesDto, MutationResultDto};

use super::{ApplicationError, protocol_failure};

/// Rebuilds note text and rejects text that the server should have stored
/// in normalized form.
fn decode_text(raw: &str) -> Result<DailyNoteText, ApplicationError> {
    match DailyNoteText::new(raw) {
        Ok(text) if text.as_str() == raw => Ok(text),
        _ => Err(protocol_failure("invalid daily note text")),
    }
}

fn decode_task_id(raw: &str) -> Result<TaskId, ApplicationError> {
    raw.parse()
        .map_err(|_| protocol_failure("invalid daily note task id"))
}

/// Decodes the notes of one day and requires them to belong to the
/// requested date.
pub(super) fn decode_daily_notes(
    dto: DailyNotesDto,
    date: NoteDate,
) -> Result<Vec<DailyNote>, ApplicationError> {
    if dto.date != date.to_string() {
        return Err(protocol_failure("daily notes are for another date"));
    }
    dto.notes
        .iter()
        .map(|note| {
            Ok(DailyNote::new(
                decode_task_id(&note.task_id)?,
                date,
                decode_text(&note.text)?,
            ))
        })
        .collect()
}

/// Decodes a save receipt and requires it to describe the note the command
/// asked for.
pub(super) fn daily_note_result(
    result: MutationResultDto,
    task_id: TaskId,
    date: NoteDate,
    text: Option<&DailyNoteText>,
) -> Result<Option<DailyNote>, ApplicationError> {
    let MutationResultDto::DailyNote {
        task_id: stored_task,
        date: stored_date,
        text: stored_text,
    } = result
    else {
        return Err(protocol_failure("wrong daily note result"));
    };
    let stored_text = stored_text.as_deref().map(decode_text).transpose()?;
    if stored_task != task_id.to_string()
        || stored_date != date.to_string()
        || stored_text.as_ref() != text
    {
        return Err(protocol_failure("daily note contradicts command"));
    }
    Ok(stored_text.map(|text| DailyNote::new(task_id, date, text)))
}

#[cfg(test)]
mod tests {
    use tracker_application::ApplicationFailureSource;
    use tracker_protocol::DailyNoteDto;

    use super::*;

    fn date() -> NoteDate {
        "2026-12-02".parse().unwrap()
    }

    fn text(raw: &str) -> DailyNoteText {
        DailyNoteText::new(raw).unwrap()
    }

    fn notes(date: &str, notes: Vec<(&str, &str)>) -> DailyNotesDto {
        DailyNotesDto {
            date: date.to_owned(),
            notes: notes
                .into_iter()
                .map(|(task_id, text)| DailyNoteDto {
                    task_id: task_id.to_owned(),
                    text: text.to_owned(),
                })
                .collect(),
        }
    }

    fn assert_protocol(error: ApplicationError, message: &str) {
        assert_eq!(
            error.failure().source(),
            ApplicationFailureSource::RemoteProtocol
        );
        assert!(error.to_string().contains(message), "{error}");
    }

    #[test]
    fn notes_of_the_requested_day_are_decoded() {
        let task_id = TaskId::generate();
        let decoded = decode_daily_notes(
            notes("2026-12-02", vec![(&task_id.to_string(), "Done")]),
            date(),
        )
        .unwrap();
        assert_eq!(decoded, vec![DailyNote::new(task_id, date(), text("Done"))]);
    }

    #[test]
    fn notes_with_another_date_ids_or_unnormalized_text_are_rejected() {
        let id = TaskId::generate().to_string();
        assert_protocol(
            decode_daily_notes(notes("2026-12-03", vec![]), date()).unwrap_err(),
            "daily notes are for another date",
        );
        assert_protocol(
            decode_daily_notes(notes("2026-12-02", vec![("nope", "x")]), date()).unwrap_err(),
            "invalid daily note task id",
        );
        for raw in [" padded", "", "a\u{1b}b"] {
            assert_protocol(
                decode_daily_notes(notes("2026-12-02", vec![(&id, raw)]), date()).unwrap_err(),
                "invalid daily note text",
            );
        }
    }

    #[test]
    fn a_receipt_must_match_the_saved_note() {
        let task_id = TaskId::generate();
        let receipt =
            |task: String, day: &str, stored: Option<&str>| MutationResultDto::DailyNote {
                task_id: task,
                date: day.to_owned(),
                text: stored.map(str::to_owned),
            };
        assert_eq!(
            daily_note_result(
                receipt(task_id.to_string(), "2026-12-02", Some("Done")),
                task_id,
                date(),
                Some(&text("Done")),
            )
            .unwrap(),
            Some(DailyNote::new(task_id, date(), text("Done")))
        );
        assert_eq!(
            daily_note_result(
                receipt(task_id.to_string(), "2026-12-02", None),
                task_id,
                date(),
                None,
            )
            .unwrap(),
            None
        );
        for (task, day, stored) in [
            (TaskId::generate().to_string(), "2026-12-02", Some("Done")),
            (task_id.to_string(), "2026-12-03", Some("Done")),
            (task_id.to_string(), "2026-12-02", Some("Other")),
            (task_id.to_string(), "2026-12-02", None),
        ] {
            assert_protocol(
                daily_note_result(
                    receipt(task, day, stored),
                    task_id,
                    date(),
                    Some(&text("Done")),
                )
                .unwrap_err(),
                "daily note contradicts command",
            );
        }
        assert_protocol(
            daily_note_result(
                MutationResultDto::TrackingAlreadyIdle,
                task_id,
                date(),
                None,
            )
            .unwrap_err(),
            "wrong daily note result",
        );
    }
}
