use super::*;
use tracker_domain::WorklogMoveError;

/// Checks every repository failure so client recovery categories cannot leak private diagnostics.
#[test]
fn repository_failures_have_stable_semantic_classifications_and_sanitized_messages() {
    let task_id = TaskId::from_uuid(uuid::Uuid::from_u128(1));
    let worklog_id = WorklogId::from_uuid(uuid::Uuid::from_u128(2));
    let project_id = ProjectId::from_uuid(uuid::Uuid::from_u128(3));
    let cases = [
        (
            RepositoryError::TaskNotFound { id: task_id },
            ApplicationFailureCategory::TaskNotFound,
            "Task not found",
        ),
        (
            RepositoryError::TaskChanged { id: task_id },
            ApplicationFailureCategory::TaskChanged,
            "Task changed in another client",
        ),
        (
            RepositoryError::WorklogNotFound { id: worklog_id },
            ApplicationFailureCategory::WorklogNotFound,
            "Worklog not found",
        ),
        (
            RepositoryError::WorklogAlreadyStopped { id: worklog_id },
            ApplicationFailureCategory::General,
            "Worklog is already stopped",
        ),
        (
            RepositoryError::WorklogChanged { id: worklog_id },
            ApplicationFailureCategory::WorklogChanged,
            "Worklog changed in another client",
        ),
        (
            RepositoryError::WorklogIsActive { id: worklog_id },
            ApplicationFailureCategory::ActiveWorklog,
            "Running worklogs cannot be deleted",
        ),
        (
            RepositoryError::WorklogHistoryChanged { task_id },
            ApplicationFailureCategory::WorklogHistoryChanged,
            "Worklog history changed",
        ),
        (
            RepositoryError::GlobalWorklogHistoryChanged,
            ApplicationFailureCategory::WorklogHistoryChanged,
            "Worklog history changed",
        ),
        (
            RepositoryError::SameTaskWorklogOverlap { id: worklog_id },
            ApplicationFailureCategory::WorklogOverlap,
            "The worklog overlaps another worklog",
        ),
        (
            RepositoryError::WorklogAlreadyExists { id: worklog_id },
            ApplicationFailureCategory::General,
            "Worklog already exists",
        ),
        (
            RepositoryError::TaskAlreadyExists { id: task_id },
            ApplicationFailureCategory::General,
            "Task already exists",
        ),
        (
            RepositoryError::ActiveWorklogExists,
            ApplicationFailureCategory::General,
            "Another worklog is active",
        ),
        (
            RepositoryError::TaskArchived { id: task_id },
            ApplicationFailureCategory::General,
            "Task is archived",
        ),
        (
            RepositoryError::TaskIsActive { id: task_id },
            ApplicationFailureCategory::ActiveTask,
            "Task has active work",
        ),
        (
            RepositoryError::InactiveTaskCandidatesChanged,
            ApplicationFailureCategory::InactiveTaskCandidatesChanged,
            "Inactive task list changed. Preview again",
        ),
        (
            RepositoryError::ProjectNotFound { id: project_id },
            ApplicationFailureCategory::General,
            "Project not found",
        ),
        (
            RepositoryError::ProjectChanged { id: project_id },
            ApplicationFailureCategory::ProjectChanged,
            "Project changed in another client",
        ),
        (
            RepositoryError::ProjectNameTaken { id: project_id },
            ApplicationFailureCategory::General,
            "Another project already has this name",
        ),
        (
            RepositoryError::ProjectArchived { id: project_id },
            ApplicationFailureCategory::General,
            "Project is archived",
        ),
        (
            RepositoryError::Constraint {
                message: "private constraint".to_owned(),
            },
            ApplicationFailureCategory::General,
            "Storage rejected the change",
        ),
        (
            RepositoryError::CorruptData {
                field: "private field",
            },
            ApplicationFailureCategory::General,
            "Stored data is invalid",
        ),
        (
            RepositoryError::Backend {
                message: "private backend".to_owned(),
            },
            ApplicationFailureCategory::General,
            "Storage error",
        ),
        (
            RepositoryError::ReportDurationOverflow,
            ApplicationFailureCategory::General,
            "Report duration is too large",
        ),
    ];

    for (error, category, message) in cases {
        let source = if matches!(
            error,
            RepositoryError::Backend { .. } | RepositoryError::CorruptData { .. }
        ) {
            crate::ApplicationFailureSource::Storage
        } else {
            crate::ApplicationFailureSource::Operation
        };
        let failure = ApplicationError::Repository(error).failure();
        assert_eq!(failure.category(), category);
        assert_eq!(failure.message(), message);
        assert_eq!(failure.source(), source);
        assert!(!failure.recovery_failed());
    }
}

#[test]
fn local_operation_failures_keep_their_safe_messages_without_recovery() {
    let cases = [
        (
            ApplicationError::InvalidWorklogCorrection(WorklogCorrectionError::EndBeforeStart),
            "corrected worklog end must not precede its start",
        ),
        (
            ApplicationError::InvalidWorklogMove(WorklogMoveError::DestinationUnchanged),
            "a worklog must move to a different task",
        ),
        (
            ApplicationError::TrackingStateChanged,
            "Tracking state changed in another client. Refreshed state.",
        ),
        (
            ApplicationError::InvalidReportRange,
            "Report end must be later than start",
        ),
        (
            ApplicationError::ReportDurationOverflow,
            "Report duration is too large",
        ),
        (
            ApplicationError::from(crate::worklog_days::LocalDateOutOfRange),
            "A timestamp has no local date in this time zone",
        ),
    ];
    for (error, message) in cases {
        let failure = error.failure();
        assert_eq!(failure.category(), ApplicationFailureCategory::General);
        assert_eq!(failure.message(), message);
        assert_eq!(failure.source(), crate::ApplicationFailureSource::Operation);
        assert!(!failure.recovery_failed());
    }
}

#[test]
fn write_and_recovery_classification_sanitizes_both_causes() {
    let error = ApplicationError::WorklogCorrectionRecovery {
        write: RepositoryError::Backend {
            message: "postgres://writer:secret@host/tracker".to_owned(),
        },
        recovery: RepositoryError::CorruptData {
            field: "account token",
        },
    };

    let failure = error.failure();

    assert_eq!(failure.category(), ApplicationFailureCategory::General);
    assert!(failure.recovery_failed());
    assert_eq!(failure.recovery_message(), Some("Stored data is invalid"));
    assert_eq!(
        failure.message(),
        "Correction failed: Storage error. State recovery failed: Stored data is invalid."
    );
    assert!(!failure.message().contains("secret"));
    assert!(!failure.message().contains("account token"));
}

#[test]
fn active_task_domain_failures_have_the_active_task_category() {
    let id = TaskId::from_uuid(uuid::Uuid::from_u128(1));
    let failure = ApplicationError::Domain(TrackingError::TaskIsActive { id }).failure();

    assert_eq!(failure.category(), ApplicationFailureCategory::ActiveTask);
    assert_eq!(
        failure.message(),
        format!("task {id} is active and cannot be archived")
    );
}

#[test]
fn semantic_factory_errors_keep_diagnostic_identifiers() {
    let id = WorklogId::from_uuid(uuid::Uuid::from_u128(2));

    assert_eq!(
        ApplicationError::worklog_changed(id),
        ApplicationError::Repository(RepositoryError::WorklogChanged { id })
    );
    assert_eq!(
        ApplicationError::correction_overlap_with_recovery_failure(id, "reload failed"),
        ApplicationError::WorklogCorrectionRecovery {
            write: RepositoryError::SameTaskWorklogOverlap { id },
            recovery: RepositoryError::Backend {
                message: "reload failed".to_owned(),
            },
        }
    );
}

#[test]
fn recovery_errors_keep_the_repository_error_as_their_source() {
    use std::error::Error as _;

    let error = ApplicationError::TrackingWrite(RepositoryError::Backend {
        message: "write failed".to_owned(),
    });
    assert!(error.source().is_some());
    let error = ApplicationError::TrackingRecovery(RepositoryError::Backend {
        message: "reload failed".to_owned(),
    });
    assert!(error.source().is_some());
    let error = ApplicationError::TaskRecovery(RepositoryError::Backend {
        message: "task reload failed".to_owned(),
    });
    assert!(error.source().is_some());
    let error = ApplicationError::WorklogCorrectionWrite {
        write: RepositoryError::Backend {
            message: "correction failed".to_owned(),
        },
    };
    assert!(error.source().is_some());
    let error = ApplicationError::WorklogCorrectionRecovery {
        write: RepositoryError::Backend {
            message: "correction failed".to_owned(),
        },
        recovery: RepositoryError::Backend {
            message: "correction reload failed".to_owned(),
        },
    };
    assert!(error.source().is_some());
    let error = ApplicationError::WorklogDeletionWrite {
        write: RepositoryError::Backend {
            message: "deletion failed".to_owned(),
        },
    };
    assert!(error.source().is_some());
    let error = ApplicationError::WorklogDeletionRecovery {
        write: RepositoryError::Backend {
            message: "deletion failed".to_owned(),
        },
        recovery: RepositoryError::Backend {
            message: "deletion reload failed".to_owned(),
        },
    };
    assert!(error.source().is_some());
}

#[test]
fn failure_sources_include_storage_in_either_cause_and_standalone_recovery() {
    use crate::ApplicationFailureSource;

    let id = WorklogId::generate();
    let backend = || RepositoryError::Backend {
        message: "private storage credentials".into(),
    };
    for error in [
        ApplicationError::Repository(backend()),
        ApplicationError::TrackingWrite(backend()),
        ApplicationError::WorklogCorrectionWrite { write: backend() },
        ApplicationError::WorklogMoveWrite { write: backend() },
        ApplicationError::WorklogDeletionWrite { write: backend() },
        ApplicationError::Repository(RepositoryError::CorruptData {
            field: "private token",
        }),
    ] {
        let failure = error.failure();
        assert_eq!(failure.source(), ApplicationFailureSource::Storage);
        assert!(!failure.recovery_failed());
        assert_eq!(failure.recovery_message(), None);
        assert!(!failure.message().contains("private"));
    }
    for error in [
        ApplicationError::TrackingRecovery(backend()),
        ApplicationError::TaskRecovery(backend()),
    ] {
        let failure = error.failure();
        assert_eq!(failure.source(), ApplicationFailureSource::Storage);
        assert!(failure.recovery_failed());
        assert_eq!(failure.recovery_message(), Some("Storage error"));
    }
    for error in [
        ApplicationError::WorklogCorrectionRecovery {
            write: RepositoryError::WorklogChanged { id },
            recovery: backend(),
        },
        ApplicationError::WorklogMoveRecovery {
            write: RepositoryError::WorklogChanged { id },
            recovery: backend(),
        },
        ApplicationError::WorklogDeletionRecovery {
            write: RepositoryError::WorklogChanged { id },
            recovery: backend(),
        },
    ] {
        let failure = error.failure();
        assert_eq!(failure.source(), ApplicationFailureSource::Storage);
        assert_eq!(
            failure.category(),
            ApplicationFailureCategory::WorklogChanged
        );
        assert!(failure.recovery_failed());
        assert_eq!(failure.recovery_message(), Some("Storage error"));
        assert!(!failure.message().contains("private"));
    }
    for error in [
        ApplicationError::WorklogCorrectionRecovery {
            write: backend(),
            recovery: RepositoryError::WorklogNotFound { id },
        },
        ApplicationError::WorklogMoveRecovery {
            write: backend(),
            recovery: RepositoryError::WorklogNotFound { id },
        },
        ApplicationError::WorklogDeletionRecovery {
            write: backend(),
            recovery: RepositoryError::WorklogNotFound { id },
        },
    ] {
        let failure = error.failure();
        assert_eq!(failure.source(), ApplicationFailureSource::Storage);
        assert!(failure.recovery_failed());
        assert_eq!(failure.recovery_message(), Some("Worklog not found"));
    }
}

#[test]
fn semantic_and_domain_failures_keep_their_categories_after_remote_recovery_fails() {
    use crate::ApplicationFailureSource;

    let id = TaskId::generate();
    for primary in [
        ApplicationError::Domain(TrackingError::TaskIsActive { id }),
        ApplicationError::semantic_failure(
            ApplicationFailureCategory::ActiveTask,
            "Task has active work",
        ),
    ] {
        let failure = primary
            .with_recovery_failure(ApplicationError::RemoteUnavailable(
                "private endpoint".into(),
            ))
            .failure();
        assert_eq!(failure.category(), ApplicationFailureCategory::ActiveTask);
        assert_eq!(
            failure.source(),
            ApplicationFailureSource::RemoteUnavailable
        );
        assert!(failure.recovery_failed());
        assert_eq!(
            failure.recovery_message(),
            Some("Tracker server is unavailable")
        );
        assert!(!failure.message().contains("private"));
    }
    let failure = ApplicationError::RemoteProtocol("private payload".into()).failure();
    assert_eq!(failure.source(), ApplicationFailureSource::RemoteProtocol);
    assert_eq!(failure.message(), "Tracker server returned invalid data");
    assert!(!failure.recovery_failed());
    let failure = ApplicationError::IncompatibleServer("Other version".into()).failure();
    assert_eq!(failure.source(), ApplicationFailureSource::RemoteProtocol);
    assert_eq!(failure.message(), "Other version");
    assert!(!failure.recovery_failed());
    let failure = ApplicationError::InvalidReportRange
        .with_recovery_failure(ApplicationError::InvalidReportRange)
        .failure();
    assert_eq!(failure.source(), ApplicationFailureSource::Operation);
    assert!(failure.recovery_failed());
}
