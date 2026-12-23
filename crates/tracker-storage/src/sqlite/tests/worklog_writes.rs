//! Random worklog writes against a list in memory that follows the domain rules.
//!
//! The overlap triggers look only at the predecessor of a new interval, which
//! is enough as long as the stored intervals are disjoint. So the model
//! compares every pair, and checks the stored rows after every write.

use std::ops::RangeInclusive;

use proptest::prelude::*;
use proptest::sample::Index;

use super::*;

/// The tags of the two tasks.
const TASKS: RangeInclusive<u32> = 1..=2;

/// Every time lies in the first minute, so that intervals often touch or overlap.
const END: i64 = 60;

#[derive(Debug, Clone, Copy)]
enum Write {
    Insert(u32, WorklogTimes),
    Correct(Index, WorklogTimes),
    Move(Index, u32),
    Split(Index, i64, Option<WorklogSplitMove>),
    Delete(Index),
}

fn times() -> impl Strategy<Value = WorklogTimes> {
    (0..40_i64, prop::option::weighted(0.8, 1..=15_i64))
        .prop_map(|(start, seconds)| WorklogTimes::new(at(start), seconds.map(|s| at(start + s))))
}

fn split_moves() -> impl Strategy<Value = WorklogSplitMove> {
    let halves = prop::sample::select(vec![WorklogSplitHalf::Earlier, WorklogSplitHalf::Later]);
    (halves, TASKS).prop_map(|(half, task)| WorklogSplitMove {
        half,
        destination_task_id: task_id(task),
    })
}

fn writes() -> impl Strategy<Value = Write> {
    let worklog = any::<Index>;
    prop_oneof![
        3 => (TASKS, times()).prop_map(|(task, times)| Write::Insert(task, times)),
        2 => (worklog(), times()).prop_map(|(index, times)| Write::Correct(index, times)),
        1 => (worklog(), TASKS).prop_map(|(index, task)| Write::Move(index, task)),
        1 => (worklog(), 0..END, prop::option::of(split_moves()))
            .prop_map(|(index, split, movement)| Write::Split(index, split, movement)),
        1 => worklog().prop_map(Write::Delete),
    ]
}

/// Whether these worklogs may be stored together.
fn compatible(worklogs: &[Worklog]) -> bool {
    let active = worklogs.iter().filter(|worklog| worklog.is_active());
    active.count() <= 1
        && worklogs.iter().enumerate().all(|(index, worklog)| {
            worklogs[index + 1..]
                .iter()
                .all(|other| !worklog.overlaps(other))
        })
}

/// Sends the write to the repository and returns the worklogs it should leave,
/// or `None` when the domain refuses the write or no worklog is stored yet.
fn send(
    repository: &SqliteRepository,
    stored: &[Worklog],
    write: Write,
    new_id: WorklogId,
) -> Option<(Result<(), StorageError>, Vec<Worklog>)> {
    let mut left = stored.to_vec();
    let mut take = |index: Index| (!left.is_empty()).then(|| left.remove(index.index(left.len())));
    let (result, written) = match write {
        Write::Insert(task, times) => {
            let new = Worklog::new(new_id, task_id(task), times.start(), times.end()).unwrap();
            (repository.insert_worklog(&new), vec![new])
        }
        Write::Correct(index, times) => {
            let old = take(index)?;
            let new = old.corrected(times, at(END)).ok()?;
            let result =
                repository.compare_and_set_worklog_times(old.id(), old.times(), new.times());
            (result.map(drop), vec![new])
        }
        Write::Move(index, task) => {
            let old = take(index)?;
            let new = old.moved_to(task_id(task)).ok()?;
            let result = repository.compare_and_move_worklog(
                old.id(),
                old.task_id(),
                old.times(),
                new.task_id(),
            );
            (result.map(drop), vec![new])
        }
        Write::Split(index, split, movement) => {
            let old = take(index)?;
            let (earlier, later) = old.split_at(at(split), new_id, at(END), movement).ok()?;
            let result =
                repository.compare_and_split_worklog(old.task_id(), old.times(), &earlier, &later);
            (result.map(drop), vec![earlier, later])
        }
        Write::Delete(index) => {
            let old = take(index)?;
            if old.is_active() {
                return None;
            }
            let result = repository.compare_and_delete_completed_worklog(
                old.id(),
                old.task_id(),
                old.times(),
            );
            (result.map(drop), Vec::new())
        }
    };
    left.extend(written);
    Some((result, left))
}

/// The stored worklogs of both tasks, ordered by identifier.
fn stored_worklogs(repository: &SqliteRepository) -> Vec<Worklog> {
    let mut worklogs = repository.list_worklogs(task_id(1)).unwrap();
    worklogs.extend(repository.list_worklogs(task_id(2)).unwrap());
    worklogs.sort_by_key(Worklog::id);
    worklogs
}

proptest! {
    // A database for each input makes this slower than the other properties,
    // so it runs a quarter of their inputs.
    #![proptest_config(ProptestConfig {
        cases: ProptestConfig::default().cases / 4,
        ..ProptestConfig::default()
    })]

    #[test]
    fn storage_accepts_exactly_the_writes_that_keep_worklogs_apart(
        writes in prop::collection::vec(writes(), 1..40),
        from in 0..END,
        length in 1..END,
        now in 0..END,
    ) {
        let repository = repo();
        for task in [named_task(1, "first"), named_task(2, "second")] {
            repository.create_task(task).unwrap();
        }
        let mut stored = Vec::new();
        for (tag, write) in (1..).zip(writes) {
            let Some((result, mut next)) = send(&repository, &stored, write, worklog_id(tag))
            else {
                continue;
            };
            let accepted = compatible(&next);
            prop_assert_eq!(result.is_ok(), accepted, "{:?} into {:?}: {:?}", write, stored, result);
            if accepted {
                next.sort_by_key(Worklog::id);
                stored = next;
            }
            prop_assert_eq!(&stored_worklogs(&repository), &stored);
        }

        let to = from + length;
        let report = repository.report_read(at(from), at(to), at(now)).unwrap();
        for task in [task_id(1), task_id(2)] {
            let expected = (from..to)
                .filter(|second| {
                    stored.iter().any(|worklog| {
                        worklog.task_id() == task
                            && worklog.start() <= at(*second)
                            && at(*second) < worklog.end().unwrap_or(at(now))
                    })
                })
                .count();
            let row = report.rows.iter().find(|row| row.task.id() == task);
            let reported = row.map_or(0, |row| row.duration.as_secs());
            prop_assert_eq!(reported, expected as i64);
        }
    }
}
