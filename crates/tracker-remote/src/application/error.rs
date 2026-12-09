use super::{
    ApplicationError, ApplicationFailureCategory, ErrorCode, ErrorDto, RemoteError,
    RemoteFailureKind, StatusCode, WorklogId,
};

pub(super) fn protocol_failure(message: &str) -> ApplicationError {
    ApplicationError::RemoteProtocol(format!("invalid server response: {message}"))
}

pub(super) fn classify_error(error: &RemoteError) -> RemoteFailureKind {
    if error.is_unavailable() {
        return RemoteFailureKind::Unavailable;
    }
    match error {
        RemoteError::Http { status, .. } if *status == StatusCode::CONFLICT => {
            RemoteFailureKind::Conflict
        }
        _ => RemoteFailureKind::Protocol,
    }
}

pub(super) fn map_application_error(
    error: &RemoteError,
    worklog_id: Option<WorklogId>,
) -> ApplicationError {
    if error.is_unavailable() {
        return ApplicationError::RemoteUnavailable(error.to_string());
    }
    if let RemoteError::Http { status, body } = error {
        if let Ok(dto) = serde_json::from_slice::<ErrorDto>(body) {
            return map_server_error(dto, worklog_id);
        }
        if *status == StatusCode::CONFLICT {
            return ApplicationError::semantic_failure(
                ApplicationFailureCategory::General,
                "Tracker state changed. Refresh and retry.",
            );
        }
    }
    ApplicationError::RemoteProtocol(error.to_string())
}

/// What a server that passed the health check says when it has no route for
/// a newer command or read.
pub const SERVER_UPDATE_REQUIRED: &str =
    "The tracker server doesn't support this command. Update the server.";

/// Maps a failed write. A server that passed the health check but has no
/// route for a newer command answers with a 404 and no error body.
pub(super) fn map_write_error(
    error: &RemoteError,
    worklog_id: Option<WorklogId>,
) -> ApplicationError {
    if let RemoteError::Http { status, body } = error
        && *status == StatusCode::NOT_FOUND
        && serde_json::from_slice::<ErrorDto>(body).is_err()
    {
        return ApplicationError::semantic_failure(
            ApplicationFailureCategory::General,
            SERVER_UPDATE_REQUIRED,
        );
    }
    map_application_error(error, worklog_id)
}

pub(super) fn map_server_error(dto: ErrorDto, worklog_id: Option<WorklogId>) -> ApplicationError {
    if dto.code == ErrorCode::Internal {
        return ApplicationError::RemoteUnavailable("remote server error".into());
    }
    ApplicationError::semantic_failure(
        error_category(dto.code, worklog_id),
        safe_message(&dto.message),
    )
}

pub(super) fn error_category(
    code: ErrorCode,
    worklog_id: Option<WorklogId>,
) -> ApplicationFailureCategory {
    match code {
        ErrorCode::InvalidRequest | ErrorCode::Conflict => ApplicationFailureCategory::General,
        ErrorCode::NotFound if worklog_id.is_some() => ApplicationFailureCategory::WorklogNotFound,
        ErrorCode::NotFound => ApplicationFailureCategory::TaskNotFound,
        other => change_category(other),
    }
}

/// Maps the codes that name what changed or blocked the request.
fn change_category(code: ErrorCode) -> ApplicationFailureCategory {
    match code {
        ErrorCode::WorklogChanged => ApplicationFailureCategory::WorklogChanged,
        ErrorCode::WorklogHistoryChanged => ApplicationFailureCategory::WorklogHistoryChanged,
        ErrorCode::WorklogOverlap => ApplicationFailureCategory::WorklogOverlap,
        ErrorCode::ActiveWorklog => ApplicationFailureCategory::ActiveWorklog,
        ErrorCode::ActiveTask => ApplicationFailureCategory::ActiveTask,
        ErrorCode::InactiveTaskCandidatesChanged => {
            ApplicationFailureCategory::InactiveTaskCandidatesChanged
        }
        ErrorCode::DailyNoteChanged => ApplicationFailureCategory::DailyNoteChanged,
        ErrorCode::InvalidRequest
        | ErrorCode::Conflict
        | ErrorCode::NotFound
        | ErrorCode::Internal => ApplicationFailureCategory::General,
    }
}

pub(super) fn safe_message(message: &str) -> String {
    let cleaned: String = message
        .chars()
        .filter(|character| !character.is_control())
        .take(512)
        .collect();
    if cleaned.is_empty() {
        "Server rejected the request".to_owned()
    } else {
        cleaned
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use tracker_application::ApplicationFailureSource;

    fn not_found(body: &[u8]) -> RemoteError {
        RemoteError::Http {
            status: StatusCode::NOT_FOUND,
            body: body.to_vec(),
        }
    }

    #[test]
    fn only_a_write_without_an_error_body_asks_for_a_server_update() {
        let update = SERVER_UPDATE_REQUIRED;
        assert_eq!(
            map_write_error(&not_found(b""), None).failure().message(),
            update
        );
        assert_eq!(
            map_application_error(&not_found(b""), None)
                .failure()
                .source(),
            ApplicationFailureSource::RemoteProtocol
        );
        let with_body = br#"{"code":"not_found","message":"Worklog not found"}"#;
        assert_eq!(
            map_write_error(&not_found(with_body), None)
                .failure()
                .message(),
            "Worklog not found"
        );
    }
}
