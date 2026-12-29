use super::*;

#[test]
fn global_query_adopts_page_task_metadata_and_tracking() {
    let alpha = task(1, "alpha");
    let beta = task(2, "beta");
    let repository = MemoryRepository::with_tasks(vec![alpha.clone()]);
    let mut application = TrackerApplication::load(repository.clone()).unwrap();
    {
        let mut data = repository.0.borrow_mut();
        data.tasks.push(TaskListItem {
            task: beta.clone(),
            latest_work_start: None,
        });
        data.worklogs.push(worklog(10, beta.id(), 200));
    }
    let page = application.all_worklogs(None).unwrap();
    assert_eq!(page.task_items.len(), 1);
    assert_eq!(page.task_items[0].task.id(), beta.id());
    assert_eq!(
        application.tasks(TaskOrdering::RecentlyWorked)[0].task.id(),
        beta.id()
    );
    assert!(
        matches!(application.current_tracking(), TrackingState::Running { worklog: active } if active.task_id() == beta.id())
    );
}

#[test]
fn worklog_queries_adopt_the_transaction_state() {
    let alpha = task(1, "alpha");
    let repository = MemoryRepository::with_tasks(vec![alpha.clone()]);
    let mut application = TrackerApplication::load(repository.clone()).unwrap();
    repository
        .0
        .borrow_mut()
        .worklogs
        .push(worklog(10, alpha.id(), 100));
    assert_eq!(
        application
            .worklogs_for_task(alpha.id(), None)
            .unwrap()
            .worklogs
            .len(),
        1
    );
    assert!(matches!(
        application.current_tracking(),
        TrackingState::Running { worklog: active }
            if active.id() == worklog(10, alpha.id(), 100).id()
    ));
    repository.0.borrow_mut().worklogs.clear();
    assert!(
        application
            .worklogs_for_task(alpha.id(), None)
            .unwrap()
            .worklogs
            .is_empty()
    );
    assert_eq!(application.current_tracking(), &TrackingState::Idle);
}

#[test]
fn a_worklog_page_replaces_requested_and_active_task_aggregates_exactly() {
    let alpha = task(1, "alpha");
    let beta = task(2, "beta");
    let alpha_work = completed_worklog(10, alpha.id(), 300, 310);
    let beta_work = worklog(11, beta.id(), 250);
    let repository = MemoryRepository::with_tasks(vec![alpha.clone(), beta.clone()]);
    repository.insert_worklog(&alpha_work).unwrap();
    repository.insert_worklog(&beta_work).unwrap();
    let mut application = TrackerApplication::load(repository.clone()).unwrap();
    assert_eq!(
        ordered_names(&application, TaskOrdering::RecentlyWorked),
        ["alpha".to_owned(), "beta".to_owned()]
    );

    repository
        .compare_and_set_worklog_times(
            alpha_work.id(),
            alpha_work.times(),
            WorklogTimes::new(at(200), Some(at(210))),
        )
        .unwrap();
    application.worklogs_for_task(alpha.id(), None).unwrap();

    assert_eq!(
        ordered_names(&application, TaskOrdering::RecentlyWorked),
        ["beta".to_owned(), "alpha".to_owned()]
    );
}

#[test]
fn a_running_history_row_wins_a_race_after_the_tracking_refresh() {
    let alpha = task(1, "alpha");
    let repository = MemoryRepository::with_tasks(vec![alpha.clone()]);
    let mut application = TrackerApplication::load(repository.clone()).unwrap();
    let active = worklog(10, alpha.id(), 100);
    repository.0.borrow_mut().worklogs.push(active.clone());
    repository.hide_next_active_read();

    let page = application.worklogs_for_task(alpha.id(), None).unwrap();

    assert_eq!(page.worklogs, vec![active.clone()]);
    assert!(matches!(
        application.current_tracking(),
        TrackingState::Running { worklog } if worklog.id() == active.id()
    ));
}

#[test]
fn deletion_canonicalizes_expected_times_and_adopts_the_transaction_aggregate() {
    let alpha = task(1, "alpha");
    let beta = task(2, "beta");
    let old_alpha = completed_worklog(10, alpha.id(), 100, 110);
    let latest_alpha = Worklog::new(
        WorklogId::from_uuid(uuid::Uuid::from_u128(11)),
        alpha.id(),
        at_nanos(300, 123_456_000),
        Some(at_nanos(310, 654_321_000)),
    )
    .unwrap();
    let beta_work = worklog(12, beta.id(), 250);
    let repository = MemoryRepository::with_tasks(vec![alpha.clone(), beta.clone()]);
    for worklog in [&old_alpha, &latest_alpha, &beta_work] {
        repository.insert_worklog(worklog).unwrap();
    }
    let mut application = TrackerApplication::load(repository.clone()).unwrap();
    repository.0.borrow_mut().fail_reads = true;

    let outcome = application
        .delete_completed_worklog(
            latest_alpha.id(),
            alpha.id(),
            WorklogTimes::new(at_nanos(300, 123_456_999), Some(at_nanos(310, 654_321_999))),
        )
        .unwrap();

    assert_eq!(outcome, latest_alpha);
    assert_eq!(
        ordered_names(&application, TaskOrdering::RecentlyWorked),
        ["beta".to_owned(), "alpha".to_owned()]
    );
    let alpha_item = application
        .tasks(TaskOrdering::RecentlyWorked)
        .into_iter()
        .find(|item| item.task.id() == alpha.id())
        .unwrap();
    assert_eq!(alpha_item.latest_work_start, Some(at(100)));
    assert!(matches!(
        application.current_tracking(),
        TrackingState::Running { worklog } if worklog.id() == beta_work.id()
    ));
    assert_eq!(repository.0.borrow().worklogs, [old_alpha, beta_work]);
}

#[test]
fn expected_active_deletion_is_rejected_before_the_repository_write() {
    let alpha = task(1, "alpha");
    let active = worklog(10, alpha.id(), 100);
    let repository = MemoryRepository::with_tasks(vec![alpha]);
    repository.insert_worklog(&active).unwrap();
    let mut application = TrackerApplication::load(repository.clone()).unwrap();

    assert_eq!(
        application.delete_completed_worklog(active.id(), active.task_id(), active.times()),
        Err(ApplicationError::WorklogDeletionWrite {
            write: RepositoryError::WorklogIsActive { id: active.id() }
        })
    );
    assert_eq!(repository.0.borrow().deletion_writes, 0);
    assert_eq!(repository.find_worklog(active.id()).unwrap(), Some(active));
}

#[test]
fn deletion_recovers_when_the_completed_target_became_active() {
    let alpha = task(1, "alpha");
    let completed = completed_worklog(10, alpha.id(), 100, 150);
    let repository = MemoryRepository::with_tasks(vec![alpha.clone()]);
    repository.insert_worklog(&completed).unwrap();
    let mut application = TrackerApplication::load(repository.clone()).unwrap();
    repository
        .rename_task(alpha.id(), TaskName::new("renamed").unwrap(), at(175))
        .unwrap();
    let active = Worklog::begin(completed.id(), completed.task_id(), completed.start());
    repository.0.borrow_mut().worklogs[0] = active.clone();

    assert_eq!(
        application.delete_completed_worklog(
            completed.id(),
            completed.task_id(),
            completed.times(),
        ),
        Err(ApplicationError::WorklogDeletionWrite {
            write: RepositoryError::WorklogIsActive { id: completed.id() }
        })
    );
    assert_eq!(repository.0.borrow().deletion_writes, 1);
    assert!(matches!(
        application.current_tracking(),
        TrackingState::Running { worklog } if worklog.id() == active.id()
    ));
    assert_eq!(
        application.task(alpha.id()).unwrap().name().as_str(),
        "renamed"
    );
    assert_eq!(repository.find_worklog(active.id()).unwrap(), Some(active));
}

#[test]
fn deletion_write_errors_reload_authoritative_state() {
    let alpha = task(1, "alpha");
    let target = completed_worklog(10, alpha.id(), 100, 150);
    let foreign = worklog(11, alpha.id(), 200);
    let repository = MemoryRepository::with_tasks(vec![alpha]);
    repository.insert_worklog(&target).unwrap();
    let mut application = TrackerApplication::load(repository.clone()).unwrap();
    repository.fail_next_write(
        RepositoryError::Backend {
            message: "write failed".to_owned(),
        },
        Some(foreign.clone()),
    );

    assert_eq!(
        application.delete_completed_worklog(target.id(), target.task_id(), target.times()),
        Err(ApplicationError::WorklogDeletionWrite {
            write: RepositoryError::Backend {
                message: "write failed".to_owned()
            }
        })
    );
    assert!(matches!(
        application.current_tracking(),
        TrackingState::Running { worklog } if worklog == &ActiveWorklog::begin(
            foreign.id(), foreign.task_id(), foreign.start()
        )
    ));
}

#[test]
fn deletion_preserves_write_and_recovery_errors() {
    let alpha = task(1, "alpha");
    let target = completed_worklog(10, alpha.id(), 100, 150);
    let repository = MemoryRepository::with_tasks(vec![alpha]);
    repository.insert_worklog(&target).unwrap();
    let mut application = TrackerApplication::load(repository.clone()).unwrap();
    let write = RepositoryError::Backend {
        message: "write failed".to_owned(),
    };
    repository.fail_next_write(write.clone(), None);
    repository.fail_recovery_after_next_write();

    assert_eq!(
        application.delete_completed_worklog(target.id(), target.task_id(), target.times()),
        Err(ApplicationError::WorklogDeletionRecovery {
            write,
            recovery: RepositoryError::Backend {
                message: "read failed".to_owned()
            }
        })
    );
    assert!(repository.0.borrow().worklogs.contains(&target));
}

#[test]
fn correction_canonicalizes_expected_and_replacement_before_validation() {
    let alpha = task(1, "alpha");
    let original = Worklog::new(
        WorklogId::from_uuid(uuid::Uuid::from_u128(10)),
        alpha.id(),
        at_nanos(100, 123_456_000),
        Some(at_nanos(100, 123_457_000)),
    )
    .unwrap();
    let repository = MemoryRepository::with_tasks(vec![alpha.clone()]);
    repository.insert_worklog(&original).unwrap();
    let mut application = TrackerApplication::load(repository.clone()).unwrap();

    let outcome = application
        .correct_worklog(
            original.id(),
            WorklogTimes::new(at_nanos(100, 123_456_999), Some(at_nanos(100, 123_457_999))),
            WorklogTimes::new(at_nanos(200, 900), Some(at_nanos(200, 1_100))),
            at_nanos(200, 1_999),
        )
        .unwrap();

    let worklog = outcome;
    assert_eq!(worklog.id(), original.id());
    assert_eq!(worklog.task_id(), alpha.id());
    assert_eq!(worklog.start(), at(200));
    assert_eq!(worklog.end(), Some(at_nanos(200, 1_000)));
    assert_eq!(
        repository.find_worklog(original.id()).unwrap(),
        Some(worklog)
    );
}

#[test]
fn correction_rejects_future_and_active_state_changes() {
    let alpha = task(1, "alpha");
    let active = worklog(10, alpha.id(), 100);
    let repository = MemoryRepository::with_tasks(vec![alpha.clone()]);
    repository.insert_worklog(&active).unwrap();
    let mut application = TrackerApplication::load(repository.clone()).unwrap();

    assert_eq!(
        application.correct_worklog(
            active.id(),
            active.times(),
            WorklogTimes::new(at(301), None),
            at(300),
        ),
        Err(ApplicationError::InvalidWorklogCorrection(
            WorklogCorrectionError::StartAfterOccurredAt
        ))
    );
    assert_eq!(
        application.correct_worklog(
            active.id(),
            active.times(),
            WorklogTimes::new(at(100), Some(at(200))),
            at(300),
        ),
        Err(ApplicationError::InvalidWorklogCorrection(
            WorklogCorrectionError::CompletionStateChanged
        ))
    );
    assert_eq!(repository.find_worklog(active.id()).unwrap(), Some(active));
}

#[test]
fn active_correction_refreshes_tracking_and_latest_work() {
    let alpha = task(1, "alpha");
    let active = worklog(10, alpha.id(), 100);
    let repository = MemoryRepository::with_tasks(vec![alpha.clone()]);
    repository.insert_worklog(&active).unwrap();
    let mut application = TrackerApplication::load(repository.clone()).unwrap();
    let list_reads = repository.0.borrow().list_reads;

    let outcome = application
        .correct_worklog(
            active.id(),
            active.times(),
            WorklogTimes::new(at(150), None),
            at(200),
        )
        .unwrap();

    assert_eq!(outcome.id(), active.id());
    assert_eq!(outcome.task_id(), alpha.id());
    assert_eq!(outcome.start(), at(150));
    assert!(outcome.is_active());
    assert!(matches!(
        application.current_tracking(),
        TrackingState::Running { worklog }
            if worklog.id() == active.id() && worklog.start() == at(150)
    ));
    assert_eq!(
        application.tasks(TaskOrdering::RecentlyWorked)[0].latest_work_start,
        Some(at(150))
    );
    assert_eq!(repository.0.borrow().list_reads, list_reads);
}

#[test]
fn correcting_another_task_adopts_the_active_tasks_exact_aggregate() {
    let active_task = task(1, "active");
    let corrected_task = task(2, "corrected");
    let active = worklog(10, active_task.id(), 600);
    let corrected = completed_worklog(11, corrected_task.id(), 400, 410);
    let repository =
        MemoryRepository::with_tasks(vec![active_task.clone(), corrected_task.clone()]);
    repository.insert_worklog(&active).unwrap();
    repository.insert_worklog(&corrected).unwrap();
    let mut application = TrackerApplication::load(repository.clone()).unwrap();

    repository
        .compare_and_set_worklog_times(
            active.id(),
            active.times(),
            WorklogTimes::new(at(540), None),
        )
        .unwrap();
    application
        .correct_worklog(
            corrected.id(),
            corrected.times(),
            WorklogTimes::new(at(350), Some(at(360))),
            at(500),
        )
        .unwrap();

    assert!(matches!(
        application.current_tracking(),
        TrackingState::Running { worklog }
            if worklog.id() == active.id() && worklog.start() == at(540)
    ));
    let active_item = application
        .tasks(TaskOrdering::RecentlyWorked)
        .into_iter()
        .find(|item| item.task.id() == active_task.id())
        .unwrap();
    assert_eq!(active_item.latest_work_start, Some(at(540)));
}

#[test]
fn completed_correction_reloads_the_true_latest_work_aggregate() {
    let alpha = task(1, "alpha");
    let beta = task(2, "beta");
    let old_alpha = completed_worklog(10, alpha.id(), 100, 110);
    let latest_alpha = completed_worklog(11, alpha.id(), 300, 310);
    let beta_work = completed_worklog(12, beta.id(), 250, 260);
    let repository = MemoryRepository::with_tasks(vec![alpha.clone(), beta.clone()]);
    for worklog in [&old_alpha, &latest_alpha, &beta_work] {
        repository.insert_worklog(worklog).unwrap();
    }
    let mut application = TrackerApplication::load(repository).unwrap();
    assert_eq!(
        ordered_names(&application, TaskOrdering::RecentlyWorked),
        ["alpha".to_owned(), "beta".to_owned()]
    );

    application
        .correct_worklog(
            latest_alpha.id(),
            latest_alpha.times(),
            WorklogTimes::new(at(200), Some(at(210))),
            at(400),
        )
        .unwrap();

    assert_eq!(
        ordered_names(&application, TaskOrdering::RecentlyWorked),
        ["beta".to_owned(), "alpha".to_owned()]
    );
    let alpha_item = application
        .tasks(TaskOrdering::RecentlyWorked)
        .into_iter()
        .find(|item| item.task.id() == alpha.id())
        .unwrap();
    assert_eq!(alpha_item.latest_work_start, Some(at(200)));
}

#[test]
fn stale_active_correction_recovers_the_stopped_state() {
    let alpha = task(1, "alpha");
    let active = worklog(10, alpha.id(), 100);
    let repository = MemoryRepository::with_tasks(vec![alpha.clone()]);
    repository.insert_worklog(&active).unwrap();
    let mut application = TrackerApplication::load(repository.clone()).unwrap();
    repository
        .rename_task(alpha.id(), TaskName::new("renamed").unwrap(), at(120))
        .unwrap();
    repository
        .stop_worklog(active.id(), active.start(), at(150))
        .unwrap();

    assert_eq!(
        application.correct_worklog(
            active.id(),
            active.times(),
            WorklogTimes::new(at(90), None),
            at(200),
        ),
        Err(ApplicationError::WorklogCorrectionWrite {
            write: RepositoryError::WorklogChanged { id: active.id() },
        })
    );
    assert_eq!(application.current_tracking(), &TrackingState::Idle);
    assert_eq!(
        application.task(alpha.id()).unwrap().name().as_str(),
        "renamed"
    );
    assert_eq!(
        application.tasks(TaskOrdering::RecentlyWorked)[0].latest_work_start,
        Some(at(100))
    );
}

#[test]
fn a_missing_correction_target_recovers_authoritative_state() {
    let alpha = task(1, "alpha");
    let repository = MemoryRepository::with_tasks(vec![alpha.clone()]);
    let mut application = TrackerApplication::load(repository.clone()).unwrap();
    let foreign = worklog(10, alpha.id(), 100);
    repository.insert_worklog(&foreign).unwrap();
    let missing = WorklogId::from_uuid(uuid::Uuid::from_u128(99));

    assert_eq!(
        application.correct_worklog(
            missing,
            WorklogTimes::new(at(50), Some(at(60))),
            WorklogTimes::new(at(55), Some(at(65))),
            at(200),
        ),
        Err(ApplicationError::WorklogCorrectionWrite {
            write: RepositoryError::WorklogNotFound { id: missing },
        })
    );
    assert!(matches!(
        application.current_tracking(),
        TrackingState::Running { worklog } if worklog.id() == foreign.id()
    ));
}

#[test]
fn correction_write_errors_recover_state_without_returning_success() {
    let alpha = task(1, "alpha");
    let original = completed_worklog(10, alpha.id(), 100, 110);
    let repository = MemoryRepository::with_tasks(vec![alpha]);
    repository.insert_worklog(&original).unwrap();
    let mut application = TrackerApplication::load(repository.clone()).unwrap();
    repository.fail_next_write(
        RepositoryError::Backend {
            message: "write failed".to_owned(),
        },
        None,
    );

    assert_eq!(
        application.correct_worklog(
            original.id(),
            original.times(),
            WorklogTimes::new(at(120), Some(at(130))),
            at(200),
        ),
        Err(ApplicationError::WorklogCorrectionWrite {
            write: RepositoryError::Backend {
                message: "write failed".to_owned(),
            },
        })
    );
    assert_eq!(
        repository.find_worklog(original.id()).unwrap(),
        Some(original)
    );
    assert_eq!(application.current_tracking(), &TrackingState::Idle);
}

#[test]
fn overlap_errors_propagate_and_leave_the_original_worklog() {
    let alpha = task(1, "alpha");
    let first = completed_worklog(10, alpha.id(), 100, 150);
    let second = completed_worklog(11, alpha.id(), 200, 250);
    let repository = MemoryRepository::with_tasks(vec![alpha]);
    repository.insert_worklog(&first).unwrap();
    repository.insert_worklog(&second).unwrap();
    let mut application = TrackerApplication::load(repository.clone()).unwrap();

    assert_eq!(
        application.correct_worklog(
            second.id(),
            second.times(),
            WorklogTimes::new(at(140), Some(at(220))),
            at(300),
        ),
        Err(ApplicationError::WorklogCorrectionWrite {
            write: RepositoryError::SameTaskWorklogOverlap { id: second.id() },
        })
    );
    assert_eq!(repository.find_worklog(second.id()).unwrap(), Some(second));
    assert_eq!(application.current_tracking(), &TrackingState::Idle);
}

#[test]
fn correction_preserves_write_and_recovery_errors() {
    let alpha = task(1, "alpha");
    let original = completed_worklog(10, alpha.id(), 100, 110);
    let repository = MemoryRepository::with_tasks(vec![alpha]);
    repository.insert_worklog(&original).unwrap();
    let mut application = TrackerApplication::load(repository.clone()).unwrap();
    let write = RepositoryError::Backend {
        message: "write failed".to_owned(),
    };
    repository.fail_next_write(write.clone(), None);
    repository.fail_recovery_after_next_write();

    assert_eq!(
        application.correct_worklog(
            original.id(),
            original.times(),
            WorklogTimes::new(at(120), Some(at(130))),
            at(200),
        ),
        Err(ApplicationError::WorklogCorrectionRecovery {
            write,
            recovery: RepositoryError::Backend {
                message: "read failed".to_owned(),
            },
        })
    );
}

#[test]
fn completed_move_updates_both_task_aggregates_without_a_follow_up_read() {
    let alpha = task(1, "alpha");
    let beta = task(2, "beta");
    let earlier_alpha = completed_worklog(10, alpha.id(), 100, 110);
    let moved = completed_worklog(11, alpha.id(), 300, 310);
    let beta_work = completed_worklog(12, beta.id(), 200, 210);
    let repository = MemoryRepository::with_tasks(vec![alpha.clone(), beta.clone()]);
    for worklog in [&earlier_alpha, &moved, &beta_work] {
        repository.insert_worklog(worklog).unwrap();
    }
    let mut application = TrackerApplication::load(repository.clone()).unwrap();
    let list_reads = repository.0.borrow().list_reads;

    let result = application
        .move_worklog(moved.id(), alpha.id(), moved.times(), beta.id())
        .unwrap();

    assert_eq!(result.id(), moved.id());
    assert_eq!(result.task_id(), beta.id());
    assert_eq!(result.times(), moved.times());
    assert_eq!(
        ordered_names(&application, TaskOrdering::RecentlyWorked),
        ["beta".to_owned(), "alpha".to_owned()]
    );
    for (task_id, latest_work_start) in [(alpha.id(), Some(at(100))), (beta.id(), Some(at(300)))] {
        let item = application
            .tasks(TaskOrdering::RecentlyWorked)
            .into_iter()
            .find(|item| item.task.id() == task_id)
            .unwrap();
        assert_eq!(item.latest_work_start, latest_work_start);
    }
    assert_eq!(repository.0.borrow().list_reads, list_reads);
}

#[test]
fn active_move_keeps_tracking_on_the_destination_task() {
    let alpha = task(1, "alpha");
    let beta = task(2, "beta");
    let earlier_alpha = completed_worklog(10, alpha.id(), 100, 110);
    let beta_work = completed_worklog(11, beta.id(), 200, 210);
    let active = worklog(12, alpha.id(), 300);
    let repository = MemoryRepository::with_tasks(vec![alpha.clone(), beta.clone()]);
    for worklog in [&earlier_alpha, &beta_work, &active] {
        repository.insert_worklog(worklog).unwrap();
    }
    let mut application = TrackerApplication::load(repository).unwrap();

    let result = application
        .move_worklog(active.id(), alpha.id(), active.times(), beta.id())
        .unwrap();

    assert_eq!(result.id(), active.id());
    assert_eq!(result.task_id(), beta.id());
    assert!(matches!(
        application.current_tracking(),
        TrackingState::Running { worklog }
            if worklog.id() == active.id() && worklog.task_id() == beta.id()
    ));
    for (task_id, latest_work_start) in [(alpha.id(), Some(at(100))), (beta.id(), Some(at(300)))] {
        let item = application
            .tasks(TaskOrdering::RecentlyWorked)
            .into_iter()
            .find(|item| item.task.id() == task_id)
            .unwrap();
        assert_eq!(item.latest_work_start, latest_work_start);
    }
}

#[test]
fn move_rejects_the_current_task_without_writing() {
    let alpha = task(1, "alpha");
    let original = completed_worklog(10, alpha.id(), 100, 110);
    let repository = MemoryRepository::with_tasks(vec![alpha.clone()]);
    repository.insert_worklog(&original).unwrap();
    let mut application = TrackerApplication::load(repository.clone()).unwrap();

    assert_eq!(
        application.move_worklog(original.id(), alpha.id(), original.times(), alpha.id()),
        Err(ApplicationError::InvalidWorklogMove(
            tracker_domain::WorklogMoveError::DestinationUnchanged
        ))
    );
    assert_eq!(
        repository.find_worklog(original.id()).unwrap(),
        Some(original)
    );
}

#[test]
fn move_rejects_each_stale_source_value_before_writing() {
    let alpha = task(1, "alpha");
    let beta = task(2, "beta");
    let original = completed_worklog(10, alpha.id(), 100, 110);

    for (source_task_id, expected) in [
        (beta.id(), original.times()),
        (alpha.id(), WorklogTimes::new(at(101), Some(at(110)))),
    ] {
        let repository = MemoryRepository::with_tasks(vec![alpha.clone(), beta.clone()]);
        repository.insert_worklog(&original).unwrap();
        let mut application = TrackerApplication::load(repository.clone()).unwrap();

        assert_eq!(
            application.move_worklog(original.id(), source_task_id, expected, beta.id()),
            Err(ApplicationError::WorklogMoveWrite {
                write: RepositoryError::WorklogChanged { id: original.id() },
            })
        );
        assert_eq!(repository.0.borrow().move_writes, 0);
    }
}

#[test]
fn failed_move_recovers_authoritative_tracking_state() {
    let alpha = task(1, "alpha");
    let beta = task(2, "beta");
    let original = completed_worklog(10, alpha.id(), 100, 110);
    let replacement_active = worklog(11, beta.id(), 200);
    let repository = MemoryRepository::with_tasks(vec![alpha.clone(), beta.clone()]);
    repository.insert_worklog(&original).unwrap();
    let mut application = TrackerApplication::load(repository.clone()).unwrap();
    let write = RepositoryError::Backend {
        message: "write failed".to_owned(),
    };
    repository.fail_next_write(write.clone(), Some(replacement_active.clone()));

    assert_eq!(
        application.move_worklog(original.id(), alpha.id(), original.times(), beta.id()),
        Err(ApplicationError::WorklogMoveWrite { write })
    );
    assert!(matches!(
        application.current_tracking(),
        TrackingState::Running { worklog }
            if worklog.id() == replacement_active.id()
                && worklog.task_id() == replacement_active.task_id()
                && worklog.start() == replacement_active.start()
    ));
    assert_eq!(
        application
            .tasks(TaskOrdering::RecentlyWorked)
            .into_iter()
            .find(|item| item.task.id() == beta.id())
            .unwrap()
            .latest_work_start,
        Some(at(200))
    );
}

#[test]
fn move_preserves_write_and_recovery_errors() {
    let alpha = task(1, "alpha");
    let beta = task(2, "beta");
    let original = completed_worklog(10, alpha.id(), 100, 110);
    let repository = MemoryRepository::with_tasks(vec![alpha.clone(), beta.clone()]);
    repository.insert_worklog(&original).unwrap();
    let mut application = TrackerApplication::load(repository.clone()).unwrap();
    let write = RepositoryError::Backend {
        message: "write failed".to_owned(),
    };
    repository.fail_next_write(write.clone(), None);
    repository.fail_recovery_after_next_write();

    assert_eq!(
        application.move_worklog(original.id(), alpha.id(), original.times(), beta.id()),
        Err(ApplicationError::WorklogMoveRecovery {
            write,
            recovery: RepositoryError::Backend {
                message: "read failed".to_owned(),
            },
        })
    );
}

#[test]
fn move_candidates_exclude_source_and_archived_tasks_and_preserve_identity_and_names() {
    let source = task(1, "Build release");
    let destination = task(2, "Build release");
    let mut archived = task(3, "Build release");
    archived.archive(at(200));
    let items = [source.clone(), destination.clone(), archived]
        .into_iter()
        .map(|task| TaskListItem {
            task,
            latest_work_start: None,
        })
        .collect::<Vec<_>>();
    let before = items.clone();
    let expected = vec![MoveCandidate {
        id: destination.id(),
        name: "Build release".to_owned(),
    }];
    assert_eq!(move_candidates_for_tasks(&items, source.id(), ""), expected);
    assert_eq!(
        move_candidates_for_tasks(&items, source.id(), "bRe"),
        expected
    );
    assert!(move_candidates_for_tasks(&items, source.id(), "rB").is_empty());
    assert!(move_candidates_for_tasks(&items, source.id(), "zz").is_empty());
    assert_eq!(items, before);
    assert!(move_candidates_for_tasks(&[], source.id(), "").is_empty());
}

#[test]
fn move_candidates_order_latest_update_or_work_before_creation_and_identity() {
    let source = task(1, "Source");
    let items = [
        (9, "Most recent update", 100, 500, Some(200)),
        (8, "Most recent work", 100, 200, Some(600)),
        (7, "Newer creation", 200, 400, None),
        (6, "Later identity", 100, 400, None),
        (5, "Earlier identity", 100, 400, Some(400)),
        (4, "Oldest activity", 300, 300, None),
    ]
    .into_iter()
    .map(|(id, name, created, updated, worked)| TaskListItem {
        task: stamped_task(id, name, created, updated),
        latest_work_start: worked.map(at),
    })
    .collect::<Vec<_>>();
    assert_eq!(
        move_candidates_for_tasks(&items, source.id(), "")
            .into_iter()
            .map(|candidate| candidate.name)
            .collect::<Vec<_>>(),
        [
            "Most recent work",
            "Most recent update",
            "Newer creation",
            "Earlier identity",
            "Later identity",
            "Oldest activity"
        ],
    );
    assert_eq!(
        move_candidates_for_tasks(&items, source.id(), "Recent")
            .into_iter()
            .map(|candidate| candidate.name)
            .collect::<Vec<_>>(),
        ["Most recent work", "Most recent update"],
    );
}

#[test]
fn move_candidates_match_unicode_lowercase_expansion_and_never_read_storage() {
    let source = task(1, "Source");
    let destination = task(2, "İssue");
    let repository = MemoryRepository::with_tasks(vec![source.clone(), destination.clone()]);
    let application = TrackerApplication::load(repository.clone()).unwrap();
    repository.0.borrow_mut().fail_reads = true;
    let expected = vec![MoveCandidate {
        id: destination.id(),
        name: "İssue".to_owned(),
    }];
    assert_eq!(
        application.move_candidates(source.id(), "i\u{307}s"),
        expected
    );
    assert_eq!(application.move_candidates(source.id(), "İs"), expected);
    assert!(application.move_candidates(source.id(), "İz").is_empty());
    assert_eq!(application.move_candidates(source.id(), ""), expected);
}

#[test]
fn active_task_search_skips_archived_tasks_and_orders_by_activity() {
    let mut archived = task(3, "Build release");
    archived.archive(at(200));
    let items = [
        (9, "Most recent update", 100, 500, Some(200)),
        (8, "Most recent work", 100, 200, Some(600)),
        (7, "Newer creation", 200, 400, None),
        (6, "Later identity", 100, 400, None),
        (5, "Earlier identity", 100, 400, Some(400)),
    ]
    .into_iter()
    .map(|(id, name, created, updated, worked)| TaskListItem {
        task: stamped_task(id, name, created, updated),
        latest_work_start: worked.map(at),
    })
    .chain([TaskListItem {
        task: archived,
        latest_work_start: None,
    }])
    .collect::<Vec<_>>();
    let before = items.clone();
    let ids = |numbers: &[u128]| {
        numbers
            .iter()
            .map(|number| TaskId::from_uuid(uuid::Uuid::from_u128(*number)))
            .collect::<Vec<_>>()
    };
    assert_eq!(
        search_active_tasks_in(&items, &[], "", SearchedProject::Any),
        ids(&[8, 9, 7, 5, 6])
    );
    assert_eq!(
        search_active_tasks_in(&items, &[], "Recent", SearchedProject::Any),
        ids(&[8, 9])
    );
    assert!(search_active_tasks_in(&items, &[], "zz", SearchedProject::Any).is_empty());
    assert!(search_active_tasks_in(&[], &[], "", SearchedProject::Any).is_empty());
    assert_eq!(items, before);
}

#[test]
fn active_task_search_matches_unicode_lowercase_expansion_and_never_reads_storage() {
    let destination = task(2, "İssue");
    let mut archived = task(3, "İssue");
    archived.archive(at(200));
    let repository = MemoryRepository::with_tasks(vec![destination.clone(), archived]);
    let application = TrackerApplication::load(repository.clone()).unwrap();
    repository.0.borrow_mut().fail_reads = true;
    let expected = vec![destination.id()];
    assert_eq!(
        application.search_active_tasks("i\u{307}s", SearchedProject::Any),
        expected
    );
    assert_eq!(
        application.search_active_tasks("İs", SearchedProject::Any),
        expected
    );
    assert!(
        application
            .search_active_tasks("İz", SearchedProject::Any)
            .is_empty()
    );
    assert_eq!(
        application.search_active_tasks("", SearchedProject::Any),
        expected
    );
}

#[test]
fn correction_rejects_zero_duration_after_microsecond_canonicalization_without_writes() {
    let alpha = task(1, "alpha");
    let original = completed_worklog(10, alpha.id(), 100, 200);
    let repository = MemoryRepository::with_tasks(vec![alpha]);
    repository.insert_worklog(&original).unwrap();
    let mut application = TrackerApplication::load(repository.clone()).unwrap();
    let pending_write = RepositoryError::Backend {
        message: "unexpected write".to_owned(),
    };
    repository.fail_next_write(pending_write.clone(), None);
    let start = Timestamp::new(150, 123_456_000).unwrap();
    for end in [start, Timestamp::new(150, 123_456_999).unwrap()] {
        assert_eq!(
            application.correct_worklog(
                original.id(),
                original.times(),
                WorklogTimes::new(start, Some(end)),
                at(300)
            ),
            Err(ApplicationError::InvalidWorklogCorrection(
                WorklogCorrectionError::ZeroDuration
            ))
        );
        assert_eq!(
            repository.find_worklog(original.id()).unwrap(),
            Some(original.clone())
        );
        assert_eq!(
            repository.0.borrow().fail_next_write,
            Some(pending_write.clone())
        );
    }
    repository.0.borrow_mut().fail_next_write = None;
    let end = Timestamp::new(150, 123_457_000).unwrap();
    let corrected = application
        .correct_worklog(
            original.id(),
            original.times(),
            WorklogTimes::new(start, Some(end)),
            at(300),
        )
        .unwrap();
    assert_eq!(corrected.start(), start);
    assert_eq!(corrected.end(), Some(end));
}

#[test]
fn the_range_read_returns_overlapping_worklogs_of_all_tasks_with_their_tasks() {
    let alpha = task(1, "alpha");
    let mut beta = task(2, "beta");
    assert!(beta.archive(at(100)));
    let repository = MemoryRepository::with_tasks(vec![alpha.clone(), beta.clone()]);
    {
        let mut data = repository.0.borrow_mut();
        data.worklogs
            .push(completed_worklog(10, beta.id(), 200, 300));
        data.worklogs
            .push(completed_worklog(11, alpha.id(), 100, 200));
        data.worklogs.push(worklog(12, alpha.id(), 300));
    }
    let mut application = TrackerApplication::load(repository.clone()).unwrap();

    // The bounds lose their nanoseconds, so the worklog that starts at 300
    // begins at the end of the range and stays out.
    let rows = application
        .worklogs_in_range(at_nanos(150, 900), at_nanos(300, 500))
        .unwrap();
    assert_eq!(
        rows,
        vec![
            TaskWorklog {
                task: alpha.clone(),
                worklog: completed_worklog(11, alpha.id(), 100, 200),
            },
            TaskWorklog {
                task: beta.clone(),
                worklog: completed_worklog(10, beta.id(), 200, 300),
            },
        ]
    );
    let running = application.worklogs_in_range(at(300), at(400)).unwrap();
    assert_eq!(running.len(), 1);
    assert_eq!(running[0].worklog, worklog(12, alpha.id(), 300));

    repository.0.borrow_mut().fail_reads = true;
    assert!(matches!(
        application.worklogs_in_range(at(0), at(400)),
        Err(ApplicationError::Repository(
            RepositoryError::Backend { .. }
        ))
    ));
}
