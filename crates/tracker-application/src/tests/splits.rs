use tracker_domain::{WorklogSplitError, WorklogSplitHalf, WorklogSplitMove};

use super::*;

fn latest_work_start(
    application: &TrackerApplication<MemoryRepository>,
    task_id: TaskId,
) -> Option<DateTime<Utc>> {
    application
        .tasks(TaskOrdering::RecentlyWorked)
        .into_iter()
        .find(|item| item.task.id() == task_id)
        .unwrap()
        .latest_work_start
}

fn later_id() -> WorklogId {
    WorklogId::from_uuid(uuid::Uuid::from_u128(99))
}

fn move_to(half: WorklogSplitHalf, task: &Task) -> Option<WorklogSplitMove> {
    Some(WorklogSplitMove {
        half,
        destination_task_id: task.id(),
    })
}

#[test]
fn completed_split_returns_both_halves_and_adopts_the_aggregate_without_a_read() {
    let alpha = task(1, "alpha");
    let original = completed_worklog(10, alpha.id(), 100, 200);
    let repository = MemoryRepository::with_tasks(vec![alpha.clone()]);
    repository.insert_worklog(&original).unwrap();
    let mut application = TrackerApplication::load(repository.clone()).unwrap();
    // Every repository read fails during the split, so success proves it adopts the
    // transaction's values without reading again.
    repository.0.borrow_mut().fail_reads = true;

    let (earlier, later) = application
        .split_worklog(&original, at(150), later_id(), None, at(300))
        .unwrap();
    repository.0.borrow_mut().fail_reads = false;

    assert_eq!(earlier, completed_worklog(10, alpha.id(), 100, 150));
    assert_eq!(later, completed_worklog(99, alpha.id(), 150, 200));
    assert_eq!(latest_work_start(&application, alpha.id()), Some(at(150)));
    assert_eq!(
        repository.find_worklog(original.id()).unwrap(),
        Some(earlier)
    );
    assert_eq!(repository.find_worklog(later_id()).unwrap(), Some(later));
}

#[test]
fn active_split_keeps_tracking_on_the_later_half() {
    let alpha = task(1, "alpha");
    let active = worklog(10, alpha.id(), 100);
    let repository = MemoryRepository::with_tasks(vec![alpha.clone()]);
    repository.insert_worklog(&active).unwrap();
    let mut application = TrackerApplication::load(repository).unwrap();

    let (earlier, later) = application
        .split_worklog(&active, at(150), later_id(), None, at(151))
        .unwrap();

    assert_eq!(earlier.end(), Some(at(150)));
    assert!(later.is_active());
    assert!(matches!(
        application.current_tracking(),
        TrackingState::Running { worklog }
            if worklog.id() == later_id() && worklog.task_id() == alpha.id()
                && worklog.start() == at(150)
    ));
}

#[test]
fn moving_the_later_half_of_an_active_split_tracks_the_destination() {
    let alpha = task(1, "alpha");
    let beta = task(2, "beta");
    let active = worklog(10, alpha.id(), 100);
    let repository = MemoryRepository::with_tasks(vec![alpha.clone(), beta.clone()]);
    repository.insert_worklog(&active).unwrap();
    let mut application = TrackerApplication::load(repository).unwrap();

    let (earlier, later) = application
        .split_worklog(
            &active,
            at(150),
            later_id(),
            move_to(WorklogSplitHalf::Later, &beta),
            at(200),
        )
        .unwrap();

    assert_eq!(earlier.task_id(), alpha.id());
    assert_eq!(later.task_id(), beta.id());
    assert!(matches!(
        application.current_tracking(),
        TrackingState::Running { worklog }
            if worklog.id() == later_id() && worklog.task_id() == beta.id()
    ));
    assert_eq!(latest_work_start(&application, alpha.id()), Some(at(100)));
    assert_eq!(latest_work_start(&application, beta.id()), Some(at(150)));
}

#[test]
fn moving_the_earlier_half_updates_both_task_aggregates() {
    let alpha = task(1, "alpha");
    let beta = task(2, "beta");
    let original = completed_worklog(10, alpha.id(), 100, 200);
    let repository = MemoryRepository::with_tasks(vec![alpha.clone(), beta.clone()]);
    repository.insert_worklog(&original).unwrap();
    let mut application = TrackerApplication::load(repository).unwrap();

    let (earlier, later) = application
        .split_worklog(
            &original,
            at(150),
            later_id(),
            move_to(WorklogSplitHalf::Earlier, &beta),
            at(300),
        )
        .unwrap();

    assert_eq!(
        (earlier.id(), earlier.task_id()),
        (original.id(), beta.id())
    );
    assert_eq!(later.task_id(), alpha.id());
    assert_eq!(latest_work_start(&application, alpha.id()), Some(at(150)));
    assert_eq!(latest_work_start(&application, beta.id()), Some(at(100)));
}

#[test]
fn split_canonicalizes_the_reviewed_times_and_the_split_time() {
    let alpha = task(1, "alpha");
    let original = completed_worklog(10, alpha.id(), 100, 200);
    let repository = MemoryRepository::with_tasks(vec![alpha.clone()]);
    repository.insert_worklog(&original).unwrap();
    let mut application = TrackerApplication::load(repository).unwrap();
    let reviewed = Worklog::new(
        original.id(),
        alpha.id(),
        at_nanos(100, 500),
        Some(at_nanos(200, 500)),
    )
    .unwrap();

    let (earlier, later) = application
        .split_worklog(&reviewed, at_nanos(150, 900), later_id(), None, at(300))
        .unwrap();

    assert_eq!(earlier.end(), Some(at(150)));
    assert_eq!(later.start(), at(150));
}

#[test]
fn invalid_split_times_are_rejected_without_writing() {
    let alpha = task(1, "alpha");
    let original = completed_worklog(10, alpha.id(), 100, 200);
    let repository = MemoryRepository::with_tasks(vec![alpha.clone()]);
    repository.insert_worklog(&original).unwrap();
    let mut application = TrackerApplication::load(repository.clone()).unwrap();

    assert_eq!(
        application.split_worklog(&original, at(200), later_id(), None, at(300)),
        Err(ApplicationError::InvalidWorklogSplit(
            WorklogSplitError::AtOrAfterEnd
        ))
    );
    assert_eq!(
        application.split_worklog(
            &original,
            at(150),
            later_id(),
            move_to(WorklogSplitHalf::Later, &alpha),
            at(300)
        ),
        Err(ApplicationError::InvalidWorklogSplit(
            WorklogSplitError::DestinationUnchanged
        ))
    );
    assert_eq!(repository.0.borrow().split_writes, 0);
    assert_eq!(
        repository.find_worklog(original.id()).unwrap(),
        Some(original)
    );
}

#[test]
fn reviewed_times_that_collapse_when_canonicalized_count_as_changed() {
    let alpha = task(1, "alpha");
    let repository = MemoryRepository::with_tasks(vec![alpha.clone()]);
    let mut application = TrackerApplication::load(repository.clone()).unwrap();
    let reviewed = Worklog::new(
        WorklogId::from_uuid(uuid::Uuid::from_u128(10)),
        alpha.id(),
        at_nanos(100, 100),
        Some(at_nanos(100, 900)),
    )
    .unwrap();

    assert_eq!(
        application.split_worklog(&reviewed, at(150), later_id(), None, at(300)),
        Err(ApplicationError::WorklogSplitWrite {
            write: RepositoryError::WorklogChanged { id: reviewed.id() },
        })
    );
    assert_eq!(repository.0.borrow().split_writes, 0);
}

#[test]
fn stale_reviewed_values_fail_and_recover_authoritative_state() {
    let alpha = task(1, "alpha");
    let beta = task(2, "beta");
    let original = completed_worklog(10, alpha.id(), 100, 200);
    let replacement_active = worklog(11, beta.id(), 400);

    for reviewed in [
        completed_worklog(10, beta.id(), 100, 200),
        completed_worklog(10, alpha.id(), 101, 200),
        completed_worklog(10, alpha.id(), 100, 201),
    ] {
        let repository = MemoryRepository::with_tasks(vec![alpha.clone(), beta.clone()]);
        repository.insert_worklog(&original).unwrap();
        let mut application = TrackerApplication::load(repository.clone()).unwrap();
        repository.insert_worklog(&replacement_active).unwrap();

        assert_eq!(
            application.split_worklog(&reviewed, at(150), later_id(), None, at(300)),
            Err(ApplicationError::WorklogSplitWrite {
                write: RepositoryError::WorklogChanged { id: original.id() },
            })
        );
        assert!(matches!(
            application.current_tracking(),
            TrackingState::Running { worklog } if worklog.id() == replacement_active.id()
        ));
        assert_eq!(
            repository.find_worklog(original.id()).unwrap(),
            Some(original.clone())
        );
    }
}

#[test]
fn split_preserves_write_and_recovery_errors() {
    let alpha = task(1, "alpha");
    let original = completed_worklog(10, alpha.id(), 100, 200);
    let repository = MemoryRepository::with_tasks(vec![alpha.clone()]);
    repository.insert_worklog(&original).unwrap();
    let mut application = TrackerApplication::load(repository.clone()).unwrap();
    let write = RepositoryError::Backend {
        message: "write failed".to_owned(),
    };
    repository.fail_next_write(write.clone(), None);
    repository.fail_recovery_after_next_write();

    let error = application
        .split_worklog(&original, at(150), later_id(), None, at(300))
        .unwrap_err();

    assert_eq!(
        error,
        ApplicationError::WorklogSplitRecovery {
            write,
            recovery: RepositoryError::Backend {
                message: "read failed".to_owned(),
            },
        }
    );
    assert!(error.failure().message().starts_with("Split failed: "));
    assert!(error.failure().recovery_failed());
}

#[test]
fn split_failures_classify_as_general_operation_failures() {
    let failure =
        ApplicationError::InvalidWorklogSplit(WorklogSplitError::AtOrBeforeStart).failure();
    assert_eq!(failure.category(), ApplicationFailureCategory::General);
    assert_eq!(failure.source(), ApplicationFailureSource::Operation);
    assert_eq!(
        failure.message(),
        "the split time must be later than the worklog start"
    );

    let failure = ApplicationError::WorklogSplitWrite {
        write: RepositoryError::SameTaskWorklogOverlap { id: later_id() },
    }
    .failure();
    assert_eq!(
        failure.category(),
        ApplicationFailureCategory::WorklogOverlap
    );
}
