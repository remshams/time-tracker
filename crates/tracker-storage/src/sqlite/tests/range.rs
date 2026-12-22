use jiff::SignedDuration;
use tracker_application::TaskWorklog;

use super::*;

fn completed(tag: u32, task: TaskId, start: Timestamp, end: Timestamp) -> Worklog {
    Worklog::new(worklog_id(tag), task, start, Some(end)).unwrap()
}

fn ids(rows: &[TaskWorklog]) -> Vec<WorklogId> {
    rows.iter().map(|row| row.worklog.id()).collect()
}

#[test]
fn the_range_read_keeps_worklogs_that_overlap_and_drops_those_that_touch() {
    let repository = repo();
    let micro = SignedDuration::from_micros(1);
    let (from, to) = (at(1_000), at(2_000));
    // Different tasks may overlap, so each worklog gets its own task.
    for (tag, start, end) in [
        (1, at(900), from),
        (2, at(910), from + micro),
        (3, to - micro, at(2_100)),
        (4, to, at(2_200)),
        (5, at(500), at(600)),
        (6, at(1_500), at(1_600)),
    ] {
        let task = named_task(tag, &format!("task {tag}"));
        repository.create_task(task.clone()).unwrap();
        repository
            .insert_worklog(&completed(tag, task.id(), start, end))
            .unwrap();
    }

    let rows = repository.worklogs_in_range(from, to).unwrap().worklogs;

    assert_eq!(rows.len(), 3);
    assert_eq!(
        rows[0].worklog,
        completed(2, task_id(2), at(910), from + micro)
    );
    assert_eq!(rows[0].task, named_task(2, "task 2"));
    assert_eq!(ids(&rows[1..]), [worklog_id(6), worklog_id(3)]);
}

#[test]
fn the_range_read_includes_the_running_worklog_and_archived_tasks_in_start_order() {
    let repository = repo();
    let alpha = named_task(1, "alpha");
    let beta = named_task(2, "beta");
    let gamma = named_task(3, "gamma");
    for task in [&alpha, &beta, &gamma] {
        repository.create_task(task.clone()).unwrap();
    }
    repository
        .insert_worklog(&completed(3, beta.id(), at(1_200), at(1_300)))
        .unwrap();
    repository
        .insert_worklog(&completed(2, alpha.id(), at(1_200), at(1_250)))
        .unwrap();
    let archived = repository.archive_task(beta.id(), at(1_400)).unwrap();
    repository
        .insert_worklog(&Worklog::begin(worklog_id(1), gamma.id(), at(900)))
        .unwrap();

    let rows = repository
        .worklogs_in_range(at(1_000), at(2_000))
        .unwrap()
        .worklogs;

    assert_eq!(ids(&rows), [worklog_id(1), worklog_id(2), worklog_id(3)]);
    assert!(rows[0].worklog.is_active());
    assert_eq!(rows[2].task, archived);
    assert!(rows[2].task.is_archived());
    assert!(
        repository
            .worklogs_in_range(at(2_000), at(1_000))
            .unwrap()
            .worklogs
            .is_empty()
    );
    let through_port = TrackerRepository::worklogs_in_range(&repository, at(1_000), at(2_000));
    assert_eq!(through_port.unwrap().worklogs, rows);
}

#[test]
fn a_corrupt_row_in_the_range_fails_the_read() {
    let repository = repo();
    let alpha = named_task(1, "alpha");
    repository.create_task(alpha.clone()).unwrap();
    repository
        .insert_worklog(&completed(1, alpha.id(), at(1_200), at(1_300)))
        .unwrap();
    repository
        .connection()
        .execute("UPDATE tasks SET name = ''", [])
        .unwrap();

    assert!(matches!(
        repository.worklogs_in_range(at(1_000), at(2_000)),
        Err(StorageError::CorruptData("task name"))
    ));
}
