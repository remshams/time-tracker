//! Daily note reads and writes, with responses checked against the request that
//! produced them.

use jiff::Timestamp;
use tracker_domain::{DailyNote, DailyNoteText, NoteDate, TaskId};
use tracker_protocol::{DailyNotesDto, MutationResultDto, SaveDailyNoteRequest};

use super::error::map_write_error;
use super::{
    ApplicationError, RemoteApplication, canonical, map_application_error, protocol_failure,
};

/// Rebuilds note text and rejects text that the server should have stored
/// in normalized form.
fn decode_text(raw: &str) -> Result<DailyNoteText, ApplicationError> {
    DailyNoteText::from_normalized(raw).map_err(|_| protocol_failure("invalid daily note text"))
}

fn decode_task_id(raw: &str) -> Result<TaskId, ApplicationError> {
    raw.parse()
        .map_err(|_| protocol_failure("invalid daily note task id"))
}

/// Decodes the notes of one day and requires them to belong to the
/// requested date.
fn decode_daily_notes(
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
fn daily_note_result(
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

impl RemoteApplication {
    /// Every note stored for the day, ordered by task ID.
    ///
    /// A server without daily notes answers with a bare 404, which is
    /// reported as a server that needs an update.
    pub async fn daily_notes(
        &mut self,
        date: NoteDate,
    ) -> Result<Vec<DailyNote>, ApplicationError> {
        self.session
            .ensure_version()
            .await
            .map_err(|error| map_application_error(&error, None))?;
        let dto: DailyNotesDto = self
            .session
            .read(&format!("v1/daily-notes/{date}"))
            .await
            // The write mapping also turns a bare 404 into "update the server",
            // which is what a server without daily notes answers.
            .map_err(|error| map_write_error(&error, None))?;
        decode_daily_notes(dto, date)
    }

    /// Stores, replaces or deletes the task's note for the day while the
    /// stored text still equals `expected`. Notes have no cached state, so a
    /// failed save needs no recovery read.
    pub async fn save_daily_note(
        &mut self,
        task_id: TaskId,
        date: NoteDate,
        expected: Option<&DailyNoteText>,
        text: Option<&DailyNoteText>,
        occurred_at: Timestamp,
    ) -> Result<Option<DailyNote>, ApplicationError> {
        self.session.begin_command();
        let body = SaveDailyNoteRequest {
            expected_text: expected.map(|text| text.as_str().to_owned()),
            text: text.map_or_else(String::new, |text| text.as_str().to_owned()),
            occurred_at: canonical(occurred_at),
            guard: Self::guard(),
        };
        self.session
            .mutation(
                reqwest::Method::PUT,
                &format!("v1/daily-notes/{date}/{task_id}"),
                &body,
                &body.guard,
                None,
                |result| daily_note_result(result, task_id, date, text),
            )
            .await
    }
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
