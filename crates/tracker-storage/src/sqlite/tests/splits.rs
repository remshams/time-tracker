// SQLite worklog split integration tests.

use super::*;

fn halves(original: &Worklog, at_seconds: i64) -> (Worklog, Worklog) {
    original
        .split_at(at(at_seconds), worklog_id(99), at(10_000), None)
        .unwrap()
}

#[test]
fn split_stores_both_halves_and_returns_every_adoption_value() {
    let repository = repo();
    let source = named_task(1, "source");
    let active_task = named_task(2, "active");
    for task in [&source, &active_task] {
        repository.create_task(task.clone()).unwrap();
    }
    let original = Worklog::new(worklog_id(1), source.id(), at(100), Some(at(200))).unwrap();
    let active = Worklog::begin(worklog_id(2), active_task.id(), at(500));
    for worklog in [&original, &active] {
        repository.insert_worklog(worklog).unwrap();
    }
    let global_before = global_revision(&repository);
    let (earlier, later) = halves(&original, 150);

    let split = repository
        .compare_and_split_worklog(source.id(), original.times(), &earlier, &later)
        .unwrap();

    assert_eq!(split.earlier_task_latest_work_start, Some(at(150)));
    assert_eq!(split.later_task_latest_work_start, Some(at(150)));
    assert_eq!(split.active_worklog, Some(active));
    assert_eq!(split.active_task_latest_work_start, Some(at(500)));
    assert_eq!(
        repository.find_worklog(earlier.id()).unwrap(),
        Some(earlier)
    );
    assert_eq!(repository.find_worklog(later.id()).unwrap(), Some(later));
    // An end-only edit and an insert keep the task's existing history order.
    assert_eq!(history_revision(&repository, source.id()), 0);
    assert!(global_revision(&repository) > global_before);
}

#[test]
fn split_of_the_active_worklog_keeps_the_later_half_running() {
    let repository = repo();
    let source = named_task(1, "source");
    repository.create_task(source.clone()).unwrap();
    let active = Worklog::begin(worklog_id(1), source.id(), at(100));
    repository.insert_worklog(&active).unwrap();
    let (earlier, later) = active
        .split_at(at(150), worklog_id(99), at(200), None)
        .unwrap();

    let split = repository
        .compare_and_split_worklog(source.id(), active.times(), &earlier, &later)
        .unwrap();

    assert_eq!(split.active_worklog, Some(later.clone()));
    assert_eq!(split.active_task_latest_work_start, Some(at(150)));
    assert_eq!(repository.active_worklog().unwrap(), Some(later));
}

#[test]
fn split_can_move_either_half_to_another_task() {
    for half in [WorklogSplitHalf::Earlier, WorklogSplitHalf::Later] {
        let repository = repo();
        let source = named_task(1, "source");
        let destination = named_task(2, "destination");
        for task in [&source, &destination] {
            repository.create_task(task.clone()).unwrap();
        }
        let active = Worklog::begin(worklog_id(1), source.id(), at(100));
        repository.insert_worklog(&active).unwrap();
        let (earlier, later) = active
            .split_at(
                at(150),
                worklog_id(99),
                at(200),
                Some(WorklogSplitMove {
                    half,
                    destination_task_id: destination.id(),
                }),
            )
            .unwrap();

        let split = repository
            .compare_and_split_worklog(source.id(), active.times(), &earlier, &later)
            .unwrap();

        let (source_latest, destination_latest) = match half {
            WorklogSplitHalf::Earlier => (at(150), at(100)),
            WorklogSplitHalf::Later => (at(100), at(150)),
        };
        assert_eq!(
            (
                split.earlier_task_latest_work_start,
                split.later_task_latest_work_start
            ),
            match half {
                WorklogSplitHalf::Earlier => (Some(destination_latest), Some(source_latest)),
                WorklogSplitHalf::Later => (Some(source_latest), Some(destination_latest)),
            }
        );
        assert_eq!(
            repository.find_worklog(earlier.id()).unwrap(),
            Some(earlier)
        );
        assert_eq!(repository.active_worklog().unwrap(), Some(later));
        let moved_earlier = half == WorklogSplitHalf::Earlier;
        for task_id in [source.id(), destination.id()] {
            assert_eq!(
                history_revision(&repository, task_id),
                i64::from(moved_earlier)
            );
        }
    }
}

#[test]
fn split_rejects_stale_and_missing_rows_without_changes() {
    let repository = repo();
    let source = named_task(1, "source");
    let other = named_task(2, "other");
    for task in [&source, &other] {
        repository.create_task(task.clone()).unwrap();
    }
    let original = Worklog::new(worklog_id(1), source.id(), at(100), Some(at(200))).unwrap();
    repository.insert_worklog(&original).unwrap();
    let (earlier, later) = halves(&original, 150);
    let missing = Worklog::new(worklog_id(50), source.id(), at(100), Some(at(200))).unwrap();
    let (missing_earlier, missing_later) = halves(&missing, 150);

    assert!(matches!(
        repository.compare_and_split_worklog(
            source.id(),
            missing.times(),
            &missing_earlier,
            &missing_later
        ),
        Err(StorageError::WorklogNotFound { id }) if id == missing.id()
    ));
    for (task_id, expected) in [
        (other.id(), original.times()),
        (source.id(), WorklogTimes::new(at(101), Some(at(200)))),
        (source.id(), WorklogTimes::new(at(100), Some(at(201)))),
        (source.id(), WorklogTimes::new(at(100), None)),
    ] {
        assert!(matches!(
            repository.compare_and_split_worklog(task_id, expected, &earlier, &later),
            Err(StorageError::WorklogChanged { id }) if id == original.id()
        ));
    }
    assert_eq!(
        repository.find_worklog(original.id()).unwrap(),
        Some(original)
    );
    assert_eq!(repository.find_worklog(later.id()).unwrap(), None);
}

#[test]
fn a_failed_insert_rolls_back_the_shortened_row() {
    let repository = repo();
    let source = named_task(1, "source");
    let archived = named_task(2, "archived");
    let destination = named_task(3, "destination");
    for task in [&source, &archived, &destination] {
        repository.create_task(task.clone()).unwrap();
    }
    repository.archive_task(archived.id(), at(50)).unwrap();
    let original = Worklog::new(worklog_id(1), source.id(), at(100), Some(at(200))).unwrap();
    let taken = Worklog::new(worklog_id(99), destination.id(), at(10), Some(at(20))).unwrap();
    let overlap = Worklog::new(worklog_id(3), destination.id(), at(160), Some(at(170))).unwrap();
    for worklog in [&original, &taken, &overlap] {
        repository.insert_worklog(worklog).unwrap();
    }
    let move_later = |destination_task_id| {
        original
            .split_at(
                at(150),
                worklog_id(98),
                at(10_000),
                Some(WorklogSplitMove {
                    half: WorklogSplitHalf::Later,
                    destination_task_id,
                }),
            )
            .unwrap()
    };
    let missing = TaskId::from_uuid(uuid::Uuid::from_u128(77));

    let (earlier, later) = halves(&original, 150);
    assert!(matches!(
        repository.compare_and_split_worklog(source.id(), original.times(), &earlier, &later),
        Err(StorageError::WorklogAlreadyExists { id }) if id == worklog_id(99)
    ));
    let (earlier, later) = move_later(archived.id());
    assert!(matches!(
        repository.compare_and_split_worklog(source.id(), original.times(), &earlier, &later),
        Err(StorageError::TaskArchived { id }) if id == archived.id()
    ));
    let (earlier, later) = move_later(missing);
    assert!(matches!(
        repository.compare_and_split_worklog(source.id(), original.times(), &earlier, &later),
        Err(StorageError::TaskNotFound { id }) if id == missing
    ));
    let (earlier, later) = move_later(destination.id());
    assert!(matches!(
        repository.compare_and_split_worklog(source.id(), original.times(), &earlier, &later),
        Err(StorageError::SameTaskWorklogOverlap { id }) if id == worklog_id(98)
    ));
    assert_eq!(
        repository.find_worklog(original.id()).unwrap(),
        Some(original)
    );
    assert_eq!(repository.find_worklog(worklog_id(98)).unwrap(), None);
}

#[test]
fn moving_the_earlier_half_reports_destination_failures() {
    let repository = repo();
    let source = named_task(1, "source");
    let archived = named_task(2, "archived");
    let destination = named_task(3, "destination");
    for task in [&source, &archived, &destination] {
        repository.create_task(task.clone()).unwrap();
    }
    repository.archive_task(archived.id(), at(50)).unwrap();
    let original = Worklog::new(worklog_id(1), source.id(), at(100), Some(at(200))).unwrap();
    let overlap = Worklog::new(worklog_id(3), destination.id(), at(120), Some(at(130))).unwrap();
    for worklog in [&original, &overlap] {
        repository.insert_worklog(worklog).unwrap();
    }
    let move_earlier = |destination_task_id| {
        original
            .split_at(
                at(150),
                worklog_id(98),
                at(10_000),
                Some(WorklogSplitMove {
                    half: WorklogSplitHalf::Earlier,
                    destination_task_id,
                }),
            )
            .unwrap()
    };
    let missing = TaskId::from_uuid(uuid::Uuid::from_u128(77));

    let (earlier, later) = move_earlier(archived.id());
    assert!(matches!(
        repository.compare_and_split_worklog(source.id(), original.times(), &earlier, &later),
        Err(StorageError::TaskArchived { id }) if id == archived.id()
    ));
    let (earlier, later) = move_earlier(missing);
    assert!(matches!(
        repository.compare_and_split_worklog(source.id(), original.times(), &earlier, &later),
        Err(StorageError::TaskNotFound { id }) if id == missing
    ));
    let (earlier, later) = move_earlier(destination.id());
    assert!(matches!(
        repository.compare_and_split_worklog(source.id(), original.times(), &earlier, &later),
        Err(StorageError::SameTaskWorklogOverlap { id }) if id == original.id()
    ));
    assert_eq!(
        repository.find_worklog(original.id()).unwrap(),
        Some(original)
    );
}

#[test]
fn the_repository_port_maps_split_errors() {
    let repository = repo();
    let source = named_task(1, "source");
    repository.create_task(source.clone()).unwrap();
    let original = Worklog::new(worklog_id(1), source.id(), at(100), Some(at(200))).unwrap();
    let (earlier, later) = halves(&original, 150);

    assert_eq!(
        TrackerRepository::compare_and_split_worklog(
            &repository,
            source.id(),
            original.times(),
            &earlier,
            &later
        ),
        Err(RepositoryError::WorklogNotFound { id: original.id() })
    );
    repository.insert_worklog(&original).unwrap();
    assert!(
        TrackerRepository::compare_and_split_worklog(
            &repository,
            source.id(),
            original.times(),
            &earlier,
            &later
        )
        .is_ok()
    );
}

#[test]
fn every_split_of_an_archived_tasks_worklog_is_rejected() {
    let repository = repo();
    let archived = named_task(1, "archived");
    let destination = named_task(2, "destination");
    for task in [&archived, &destination] {
        repository.create_task(task.clone()).unwrap();
    }
    let original = Worklog::new(worklog_id(1), archived.id(), at(100), Some(at(200))).unwrap();
    repository.insert_worklog(&original).unwrap();
    repository.archive_task(archived.id(), at(300)).unwrap();

    for half in [
        None,
        Some(WorklogSplitHalf::Earlier),
        Some(WorklogSplitHalf::Later),
    ] {
        let (earlier, later) = original
            .split_at(
                at(150),
                worklog_id(99),
                at(10_000),
                half.map(|half| WorklogSplitMove {
                    half,
                    destination_task_id: destination.id(),
                }),
            )
            .unwrap();
        assert!(
            matches!(
                repository.compare_and_split_worklog(archived.id(), original.times(), &earlier, &later),
                Err(StorageError::TaskArchived { id }) if id == archived.id()
            ),
            "{half:?}"
        );
    }
    assert_eq!(
        repository.find_worklog(original.id()).unwrap(),
        Some(original)
    );
    assert_eq!(repository.find_worklog(worklog_id(99)).unwrap(), None);
}
