//! Daily note reads and reviewed saves.

use axum::Json;
use axum::extract::rejection::JsonRejection;
use axum::extract::{Path as RoutePath, State};
use tracker_domain::{DailyNoteText, NoteDate};
use tracker_protocol::{
    DailyNoteDto, DailyNotesDto, MutationDto, MutationResultDto, SaveDailyNoteRequest,
};

use crate::core::{Shared, lock};
use crate::error::{ApiError, ApiResult, fingerprint, payload, task_id};

fn note_date(raw: &str) -> Result<NoteDate, ApiError> {
    raw.parse()
        .map_err(|error: tracker_domain::NoteDateError| ApiError::invalid(&error.to_string()))
}

fn note_text(raw: &str) -> Result<Option<DailyNoteText>, ApiError> {
    DailyNoteText::optional(raw).map_err(|error| ApiError::invalid(&error.to_string()))
}

/// Every note stored for the date in the route, including notes of archived tasks.
pub(super) async fn daily_notes(
    State(shared): State<Shared>,
    RoutePath(raw_date): RoutePath<String>,
) -> ApiResult<DailyNotesDto> {
    let date = note_date(&raw_date)?;
    let core = lock(&shared)?;
    let notes = core.app.daily_notes(date)?;
    Ok(Json(DailyNotesDto {
        date: date.to_string(),
        notes: notes.iter().map(DailyNoteDto::from).collect(),
    }))
}

/// Stores or deletes one task's note for the date, guarded by the reviewed text.
pub(super) async fn save_daily_note(
    State(shared): State<Shared>,
    RoutePath((raw_date, raw_task_id)): RoutePath<(String, String)>,
    input: Result<Json<SaveDailyNoteRequest>, JsonRejection>,
) -> ApiResult<MutationDto> {
    let request = payload(input)?;
    let date = note_date(&raw_date)?;
    let id = task_id(&raw_task_id)?;
    let expected = request
        .expected_text
        .as_deref()
        .map(note_text)
        .transpose()?
        .flatten();
    let text = note_text(&request.text)?;
    let key = fingerprint(
        &format!("PUT /v1/daily-notes/{raw_date}/{raw_task_id}"),
        &request,
    )?;
    let mut core = lock(&shared)?;
    let response = core.execute(&request.guard, key, |app| {
        let note = app.save_daily_note(
            id,
            date,
            expected.as_ref(),
            text.as_ref(),
            request.occurred_at,
        )?;
        Ok(MutationResultDto::DailyNote {
            task_id: id.to_string(),
            date: date.to_string(),
            text: note.map(|note| note.text().as_str().to_owned()),
        })
    })?;
    Ok(Json(response))
}
