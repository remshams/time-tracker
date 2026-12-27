//! What a client gets for a failed operation: a message for the user and the technical reason for its log.

use tracker_application::{ApplicationError, ApplicationFailureSource};

#[derive(Debug)]
pub(crate) struct BridgeError {
    /// What the user reads.
    pub message: String,
    pub kind: &'static str,
    pub uncertain: bool,
    /// The technical reason of a failed request to the server, with its URL. Clients log it and never show it.
    pub detail: Option<String>,
}

impl BridgeError {
    /// Describes a failed operation, which may have used the server.
    pub(crate) fn new(error: &ApplicationError, kind: &'static str, uncertain: bool) -> Self {
        Self {
            message: user_message(error),
            kind,
            uncertain,
            detail: matches!(
                error.failure().source(),
                ApplicationFailureSource::RemoteUnavailable
                    | ApplicationFailureSource::RemoteProtocol
            )
            .then(|| log_text(&error.to_string())),
        }
    }
}

/// Keeps a log entry on one line and short, because it can quote the server's answer.
fn log_text(text: &str) -> String {
    text.chars()
        .map(|character| {
            if character.is_control() {
                ' '
            } else {
                character
            }
        })
        .take(1000)
        .collect()
}

/// Says in plain words what went wrong and, for a server problem, what the user can check.
fn user_message(error: &ApplicationError) -> String {
    match error {
        ApplicationError::RemoteUnavailable(_) => {
            "The tracker server is unavailable. Check that it's running without errors and that \
             this computer can reach it."
                .to_owned()
        }
        ApplicationError::RemoteProtocol(_) => {
            "The tracker server sent an answer that this app can't read. Check that the server and \
             the app have the same version."
                .to_owned()
        }
        ApplicationError::Recovery { primary, recovery } => {
            let message = user_message(primary);
            if matches!(
                **primary,
                ApplicationError::RemoteUnavailable(_) | ApplicationError::RemoteProtocol(_)
            ) {
                // The reload failed too, most likely for the same reason.
                return message;
            }
            format!(
                "{}. The data could not be reloaded. {}",
                message.trim_end_matches('.'),
                user_message(recovery)
            )
        }
        _ => error.failure().message().to_owned(),
    }
}

impl From<String> for BridgeError {
    fn from(message: String) -> Self {
        Self {
            message,
            kind: "general",
            uncertain: false,
            detail: None,
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use tracker_application::ApplicationFailureCategory;

    #[test]
    fn the_message_names_the_first_server_problem_and_keeps_the_text_of_other_failures() {
        let unavailable = || ApplicationError::RemoteUnavailable("http://host/v1/tasks".into());
        let unreadable = || ApplicationError::RemoteProtocol("line 1 column 1".into());
        let refused = || {
            ApplicationError::semantic_failure(ApplicationFailureCategory::General, "Name is taken")
        };
        for (error, start) in [
            (unavailable(), "The tracker server is unavailable. Check"),
            (unreadable(), "The tracker server sent an answer that"),
            (
                unavailable().with_recovery_failure(unreadable()),
                "The tracker server is unavailable. Check",
            ),
            (
                unreadable().with_recovery_failure(unavailable()),
                "The tracker server sent an answer that",
            ),
            (
                refused().with_recovery_failure(unavailable()),
                "Name is taken. The data could not be reloaded. The tracker server is unavailable.",
            ),
        ] {
            let mapped = BridgeError::new(&error, "general", false);
            assert!(mapped.message.starts_with(start), "{mapped:?}");
            assert!(
                !mapped.message.contains("State recovery failed: The"),
                "{mapped:?}"
            );
            assert!(!mapped.message.contains("http://"), "{mapped:?}");
            assert_eq!(mapped.detail, Some(error.to_string()));
        }
        assert_eq!(BridgeError::new(&refused(), "general", false).detail, None);
    }

    #[test]
    fn the_log_text_stays_on_one_short_line() {
        let error = ApplicationError::RemoteProtocol(format!("a\nb\u{1b}[31m{}", "x".repeat(2000)));
        let detail = BridgeError::new(&error, "protocol", false).detail.unwrap();
        assert!(detail.contains("a b [31mx"), "{detail}");
        assert!(!detail.contains(char::is_control));
        assert_eq!(detail.len(), 1000);
    }
}
