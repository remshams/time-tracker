//! Worklogs.
//!
//! One task has many worklogs. A worklog without an end time is active; at
//! most one worklog is active across the whole tracker.

use jiff::Timestamp;

use crate::ids::{TaskId, WorklogId};

/// A correction, split, start or stop names a time before
/// 1970-01-01T00:00:00Z.
///
/// Nobody tracked work then, and a year typed with two digits lands there: a
/// date field reads `26` as the year 26. Reading doesn't check the limit, so a
/// stored earlier time stays readable. A correction must leave both times in
/// 1970 or later.
#[derive(Debug, Clone, Copy, PartialEq, Eq, thiserror::Error)]
#[error("times before 1970 can't be saved; enter the year with four digits")]
pub struct TimeTooEarly;

/// Requires a time that a write is about to store to lie in 1970 or later.
pub(crate) fn check_new_time(at: Timestamp) -> Result<(), TimeTooEarly> {
    if at < Timestamp::UNIX_EPOCH {
        return Err(TimeTooEarly);
    }
    Ok(())
}

/// The editable timestamps of a worklog.
///
/// This value carries no identity or task identifier. Callers can use it as
/// an optimistic-concurrency version or as proposed replacement timestamps
/// without gaining a way to move a worklog to another task.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct WorklogTimes {
    start: Timestamp,
    end: Option<Timestamp>,
}

impl WorklogTimes {
    /// Creates a timestamp pair. Domain validation happens when the pair is
    /// applied to a worklog.
    pub fn new(start: Timestamp, end: Option<Timestamp>) -> Self {
        Self { start, end }
    }

    /// Returns the start timestamp.
    pub fn start(&self) -> Timestamp {
        self.start
    }

    /// Returns the optional end timestamp.
    pub fn end(&self) -> Option<Timestamp> {
        self.end
    }

    /// Whether these timestamps describe an active worklog.
    pub fn is_active(&self) -> bool {
        self.end.is_none()
    }

    /// Requires completed worklogs to end after their start timestamp.
    pub fn validate(&self) -> Result<(), WorklogError> {
        if self.end.is_some_and(|end| end < self.start) {
            return Err(WorklogError::EndBeforeStart);
        }
        if self.end == Some(self.start) {
            return Err(WorklogError::ZeroDuration);
        }
        Ok(())
    }

    /// Checks replacement timestamps without requiring worklog identity.
    ///
    /// Call `validate` first when these original timestamps came from input.
    pub fn validate_correction(
        &self,
        replacement: Self,
        occurred_at: Timestamp,
    ) -> Result<(), WorklogCorrectionError> {
        if self.is_active() != replacement.is_active() {
            return Err(WorklogCorrectionError::CompletionStateChanged);
        }
        // Before the order, because an end in the year 26 also precedes its start.
        check_new_time(replacement.start)?;
        replacement.end.map_or(Ok(()), check_new_time)?;
        replacement
            .validate()
            .map_err(WorklogCorrectionError::from_interval)?;
        if replacement.start > occurred_at {
            return Err(WorklogCorrectionError::StartAfterOccurredAt);
        }
        if replacement.end.is_some_and(|end| end > occurred_at) {
            return Err(WorklogCorrectionError::EndAfterOccurredAt);
        }
        Ok(())
    }
}

/// A recorded interval spent on a task.
///
/// `end` is `None` while the worklog is active. A completed worklog always
/// has an end time later than its start time.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Worklog {
    id: WorklogId,
    task_id: TaskId,
    start: Timestamp,
    end: Option<Timestamp>,
}

/// Why a worklog could not be built.
#[derive(Debug, Clone, Copy, PartialEq, Eq, thiserror::Error)]
pub enum WorklogError {
    /// A completed worklog has no elapsed time.
    #[error("worklog end must be later than its start")]
    ZeroDuration,
    /// The end time precedes the start time.
    #[error("worklog end must not precede its start")]
    EndBeforeStart,
}

/// Why a worklog correction was rejected.
#[derive(Debug, Clone, Copy, PartialEq, Eq, thiserror::Error)]
pub enum WorklogCorrectionError {
    /// The corrected completed worklog has no elapsed time.
    #[error("corrected worklog end must be later than its start")]
    ZeroDuration,
    /// The corrected end time precedes the corrected start time.
    #[error("corrected worklog end must not precede its start")]
    EndBeforeStart,
    /// A correction tried to complete an active worklog or reactivate a
    /// completed one.
    #[error("a correction must preserve whether the worklog is active or completed")]
    CompletionStateChanged,
    /// The corrected start is later than the operation timestamp.
    #[error("corrected worklog start must not be later than occurred_at")]
    StartAfterOccurredAt,
    /// The corrected end is later than the operation timestamp.
    #[error("corrected worklog end must not be later than occurred_at")]
    EndAfterOccurredAt,
    /// The corrected start or end lies before 1970.
    #[error(transparent)]
    TooEarly(#[from] TimeTooEarly),
}

impl WorklogCorrectionError {
    fn from_interval(error: WorklogError) -> Self {
        match error {
            WorklogError::ZeroDuration => Self::ZeroDuration,
            WorklogError::EndBeforeStart => Self::EndBeforeStart,
        }
    }
}

/// Why a worklog move was rejected.
#[derive(Debug, Clone, Copy, PartialEq, Eq, thiserror::Error)]
pub enum WorklogMoveError {
    /// The destination already owns the worklog.
    #[error("a worklog must move to a different task")]
    DestinationUnchanged,
}

/// Why a worklog split was rejected.
#[derive(Debug, Clone, Copy, PartialEq, Eq, thiserror::Error)]
pub enum WorklogSplitError {
    /// The split time is not later than the worklog start.
    #[error("the split time must be later than the worklog start")]
    AtOrBeforeStart,
    /// The split time is not earlier than the end of a completed worklog.
    #[error("the split time must be earlier than the worklog end")]
    AtOrAfterEnd,
    /// The split time of an active worklog is not earlier than the operation
    /// timestamp.
    #[error("the split time of a running worklog must be in the past")]
    NotBeforeOccurredAt,
    /// The later half would reuse the identity the earlier half keeps.
    #[error("the later half of a split needs a new worklog id")]
    LaterIdUnchanged,
    /// The half to move already belongs to the destination task.
    #[error("a split half must move to a different task")]
    DestinationUnchanged,
    /// The split time lies before 1970.
    #[error(transparent)]
    TooEarly(#[from] TimeTooEarly),
}

/// One half of a split worklog.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum WorklogSplitHalf {
    /// The half from the original start to the split time.
    Earlier,
    /// The half from the split time to the original end.
    Later,
}

/// Assigns one half of a split worklog to another task.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct WorklogSplitMove {
    pub half: WorklogSplitHalf,
    pub destination_task_id: TaskId,
}

impl Worklog {
    /// Builds a worklog from stored values, requiring positive completed duration.
    pub fn new(
        id: WorklogId,
        task_id: TaskId,
        start: Timestamp,
        end: Option<Timestamp>,
    ) -> Result<Self, WorklogError> {
        WorklogTimes::new(start, end).validate()?;
        Ok(Self {
            id,
            task_id,
            start,
            end,
        })
    }

    /// Builds a new active worklog with no end time.
    pub fn begin(id: WorklogId, task_id: TaskId, start: Timestamp) -> Self {
        Self {
            id,
            task_id,
            start,
            end: None,
        }
    }

    /// Returns the stable worklog identifier.
    pub fn id(&self) -> WorklogId {
        self.id
    }

    /// Returns the task this time belongs to.
    pub fn task_id(&self) -> TaskId {
        self.task_id
    }

    /// Returns the start timestamp.
    pub fn start(&self) -> Timestamp {
        self.start
    }

    /// Returns the optional end timestamp.
    pub fn end(&self) -> Option<Timestamp> {
        self.end
    }

    /// Whether this worklog is active.
    pub fn is_active(&self) -> bool {
        self.end.is_none()
    }

    /// Returns the timestamps used for optimistic concurrency.
    pub fn times(&self) -> WorklogTimes {
        WorklogTimes::new(self.start, self.end)
    }

    /// Whether this worklog overlaps another worklog for the same task.
    ///
    /// Intervals are half-open. Touching boundaries do not overlap, and active
    /// intervals extend indefinitely. Worklogs for different tasks never overlap.
    pub fn overlaps(&self, other: &Self) -> bool {
        if self.task_id != other.task_id {
            return false;
        }

        let self_starts_before_other_ends = other.end.is_none_or(|end| self.start < end);
        let other_starts_before_self_ends = self.end.is_none_or(|end| other.start < end);
        self_starts_before_other_ends && other_starts_before_self_ends
    }

    /// Returns a corrected copy while preserving identity, task, and active
    /// state.
    ///
    /// Completed worklogs may change both timestamps. Active worklogs may
    /// change only their start because a correction cannot stop or reactivate
    /// a worklog. Corrected timestamps cannot be later than `occurred_at` or
    /// lie before 1970.
    pub fn corrected(
        &self,
        replacement: WorklogTimes,
        occurred_at: Timestamp,
    ) -> Result<Self, WorklogCorrectionError> {
        self.times().validate_correction(replacement, occurred_at)?;
        Ok(Self {
            id: self.id,
            task_id: self.task_id,
            start: replacement.start(),
            end: replacement.end(),
        })
    }

    /// Returns a copy assigned to a different task.
    ///
    /// A move preserves the worklog's identity and timestamps, including
    /// whether it is active. Repository implementations enforce that the
    /// destination task exists and accepts worklogs.
    pub fn moved_to(&self, destination_task_id: TaskId) -> Result<Self, WorklogMoveError> {
        if destination_task_id == self.task_id {
            return Err(WorklogMoveError::DestinationUnchanged);
        }
        Ok(Self {
            id: self.id,
            task_id: destination_task_id,
            start: self.start,
            end: self.end,
        })
    }

    /// Splits this worklog at `at` into two adjacent worklogs.
    ///
    /// The earlier half keeps this worklog's identity and ends at `at`. The
    /// later half gets `later_id`, starts at `at` and keeps the original end,
    /// so it stays active when this worklog is active. `at` must lie strictly
    /// inside the interval and not before 1970; for an active worklog it must
    /// also be earlier than `occurred_at`. With `movement`, the chosen half
    /// belongs to the destination task. Repository implementations enforce that
    /// the destination exists, accepts worklogs and has no overlapping worklog.
    pub fn split_at(
        &self,
        at: Timestamp,
        later_id: WorklogId,
        occurred_at: Timestamp,
        movement: Option<WorklogSplitMove>,
    ) -> Result<(Self, Self), WorklogSplitError> {
        if later_id == self.id {
            return Err(WorklogSplitError::LaterIdUnchanged);
        }
        check_new_time(at)?;
        if at <= self.start {
            return Err(WorklogSplitError::AtOrBeforeStart);
        }
        match self.end {
            Some(end) if at >= end => return Err(WorklogSplitError::AtOrAfterEnd),
            None if at >= occurred_at => return Err(WorklogSplitError::NotBeforeOccurredAt),
            _ => {}
        }
        let (earlier_task_id, later_task_id) = match movement {
            None => (self.task_id, self.task_id),
            Some(movement) if movement.destination_task_id == self.task_id => {
                return Err(WorklogSplitError::DestinationUnchanged);
            }
            Some(WorklogSplitMove {
                half: WorklogSplitHalf::Earlier,
                destination_task_id,
            }) => (destination_task_id, self.task_id),
            Some(WorklogSplitMove {
                half: WorklogSplitHalf::Later,
                destination_task_id,
            }) => (self.task_id, destination_task_id),
        };
        let earlier = Self {
            id: self.id,
            task_id: earlier_task_id,
            start: self.start,
            end: Some(at),
        };
        let later = Self {
            id: later_id,
            task_id: later_task_id,
            start: at,
            end: self.end,
        };
        Ok((earlier, later))
    }
}

/// The worklog that is currently running.
///
/// This type cannot represent a stopped worklog, so the tracker's running
/// state keeps the "end is unset" invariant by construction.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ActiveWorklog {
    id: WorklogId,
    task_id: TaskId,
    start: Timestamp,
}

impl ActiveWorklog {
    /// Starts tracking the given task at the given instant.
    pub fn begin(id: WorklogId, task_id: TaskId, start: Timestamp) -> Self {
        Self { id, task_id, start }
    }

    /// Returns the identifier of the underlying worklog.
    pub fn id(&self) -> WorklogId {
        self.id
    }

    /// Returns the task being tracked.
    pub fn task_id(&self) -> TaskId {
        self.task_id
    }

    /// Returns when tracking started.
    pub fn start(&self) -> Timestamp {
        self.start
    }

    /// Stops the worklog at the given instant.
    ///
    /// Fails when `at` lies before 1970 or is not later than the start time.
    /// The worklog stays untouched.
    pub fn stop(self, at: Timestamp) -> Result<Worklog, crate::tracking::TrackingError> {
        check_new_time(at)?;
        if at < self.start {
            return Err(crate::tracking::TrackingError::StopBeforeStart {
                worklog_id: self.id,
                start: self.start,
                stop_at: at,
            });
        }
        if at == self.start {
            return Err(crate::tracking::TrackingError::StopAtStart {
                worklog_id: self.id,
                start: self.start,
            });
        }
        Ok(Worklog {
            id: self.id,
            task_id: self.task_id,
            start: self.start,
            end: Some(at),
        })
    }

    /// Views the active worklog as a plain worklog with no end time.
    pub fn to_worklog(&self) -> Worklog {
        Worklog {
            id: self.id,
            task_id: self.task_id,
            start: self.start,
            end: None,
        }
    }
}

#[cfg(test)]
mod tests {
    use proptest::prelude::*;

    use super::*;
    use crate::task::{Task, TaskName};
    use crate::tracking::{Tracker, TrackingError};

    fn worklog_id(tag: u32) -> WorklogId {
        WorklogId::from_uuid(uuid::Uuid::from_u128(tag as u128))
    }

    fn task_id(tag: u32) -> TaskId {
        TaskId::from_uuid(uuid::Uuid::from_u128(tag as u128))
    }

    fn at(seconds: i64) -> Timestamp {
        Timestamp::from_second(seconds).unwrap()
    }

    #[test]
    fn timestamp_pairs_validate_without_worklog_identity() {
        assert_eq!(WorklogTimes::new(at(100), None).validate(), Ok(()));
        assert_eq!(
            WorklogTimes::new(at(100), Some(at(100))).validate(),
            Err(WorklogError::ZeroDuration)
        );
        assert_eq!(WorklogTimes::new(at(100), Some(at(200))).validate(), Ok(()));
        assert_eq!(
            WorklogTimes::new(at(200), Some(at(100))).validate(),
            Err(WorklogError::EndBeforeStart)
        );
    }

    #[test]
    fn identity_free_correction_checks_preserve_error_precedence_and_boundaries() {
        let original = WorklogTimes::new(at(100), Some(at(200)));
        assert_eq!(
            original.validate_correction(WorklogTimes::new(at(301), None), at(300)),
            Err(WorklogCorrectionError::CompletionStateChanged)
        );
        assert_eq!(
            original.validate_correction(WorklogTimes::new(at(302), Some(at(301))), at(300)),
            Err(WorklogCorrectionError::EndBeforeStart)
        );
        assert_eq!(
            original.validate_correction(WorklogTimes::new(at(301), Some(at(302))), at(300)),
            Err(WorklogCorrectionError::StartAfterOccurredAt)
        );
        assert_eq!(
            original.validate_correction(WorklogTimes::new(at(100), Some(at(301))), at(300)),
            Err(WorklogCorrectionError::EndAfterOccurredAt)
        );
        assert_eq!(
            original.validate_correction(WorklogTimes::new(at(300), Some(at(300))), at(300)),
            Err(WorklogCorrectionError::ZeroDuration)
        );
        assert_eq!(
            WorklogTimes::new(at(100), None)
                .validate_correction(WorklogTimes::new(at(300), None), at(300)),
            Ok(())
        );
    }

    #[test]
    fn new_accepts_active_and_positive_completed_worklogs() {
        let active = Worklog::new(worklog_id(1), task_id(1), at(100), None).unwrap();
        assert_eq!(active.end(), None);
        assert_eq!(
            Worklog::new(worklog_id(2), task_id(1), at(100), Some(at(100))),
            Err(WorklogError::ZeroDuration)
        );
        let completed = Worklog::new(worklog_id(3), task_id(1), at(100), Some(at(200))).unwrap();
        assert_eq!(completed.end(), Some(at(200)));
    }

    #[test]
    fn new_rejects_end_before_start() {
        let error = Worklog::new(worklog_id(1), task_id(1), at(200), Some(at(199)))
            .expect_err("backwards interval must fail");
        assert_eq!(error, WorklogError::EndBeforeStart);
    }

    #[test]
    fn worklogs_for_different_tasks_do_not_overlap() {
        let first = Worklog::new(worklog_id(1), task_id(1), at(100), Some(at(200))).unwrap();
        let second = Worklog::begin(worklog_id(2), task_id(2), at(150));

        assert!(!first.overlaps(&second));
        assert!(!second.overlaps(&first));
    }

    #[test]
    fn completed_correction_changes_both_times_and_preserves_identity() {
        let original = Worklog::new(worklog_id(1), task_id(2), at(100), Some(at(200))).unwrap();
        let corrected = original
            .corrected(WorklogTimes::new(at(120), Some(at(220))), at(300))
            .unwrap();

        assert_eq!(corrected.id(), original.id());
        assert_eq!(corrected.task_id(), original.task_id());
        assert_eq!(corrected.start(), at(120));
        assert_eq!(corrected.end(), Some(at(220)));
    }

    #[test]
    fn active_correction_changes_only_the_start_and_preserves_identity() {
        let original = Worklog::begin(worklog_id(1), task_id(2), at(100));
        let corrected = original
            .corrected(WorklogTimes::new(at(120), None), at(300))
            .unwrap();

        assert_eq!(corrected.id(), original.id());
        assert_eq!(corrected.task_id(), original.task_id());
        assert_eq!(corrected.start(), at(120));
        assert_eq!(corrected.end(), None);
    }

    #[test]
    fn move_preserves_identity_timestamps_and_completion_state() {
        let completed = Worklog::new(worklog_id(1), task_id(1), at(100), Some(at(200))).unwrap();
        let moved_completed = completed.moved_to(task_id(2)).unwrap();
        assert_eq!(moved_completed.id(), completed.id());
        assert_eq!(moved_completed.task_id(), task_id(2));
        assert_eq!(moved_completed.times(), completed.times());
        assert!(!moved_completed.is_active());

        let active = Worklog::begin(worklog_id(2), task_id(1), at(300));
        let moved_active = active.moved_to(task_id(2)).unwrap();
        assert_eq!(moved_active.id(), active.id());
        assert_eq!(moved_active.task_id(), task_id(2));
        assert_eq!(moved_active.times(), active.times());
        assert!(moved_active.is_active());
    }

    #[test]
    fn move_rejects_the_current_task() {
        let worklog = Worklog::begin(worklog_id(1), task_id(1), at(100));
        assert_eq!(
            worklog.moved_to(task_id(1)),
            Err(WorklogMoveError::DestinationUnchanged)
        );
    }

    #[test]
    fn split_keeps_the_identity_on_the_earlier_half_and_the_end_on_the_later_half() {
        let completed = Worklog::new(worklog_id(1), task_id(1), at(100), Some(at(200))).unwrap();
        let (earlier, later) = completed
            .split_at(at(150), worklog_id(2), at(300), None)
            .unwrap();
        assert_eq!(
            earlier,
            Worklog::new(worklog_id(1), task_id(1), at(100), Some(at(150))).unwrap()
        );
        assert_eq!(
            later,
            Worklog::new(worklog_id(2), task_id(1), at(150), Some(at(200))).unwrap()
        );
    }

    #[test]
    fn split_of_an_active_worklog_keeps_the_later_half_active() {
        let active = Worklog::begin(worklog_id(1), task_id(1), at(100));
        let (earlier, later) = active
            .split_at(at(150), worklog_id(2), at(151), None)
            .unwrap();
        assert_eq!(earlier.times(), WorklogTimes::new(at(100), Some(at(150))));
        assert_eq!(later, Worklog::begin(worklog_id(2), task_id(1), at(150)));
    }

    #[test]
    fn split_rejects_times_outside_the_interval() {
        let completed = Worklog::new(worklog_id(1), task_id(1), at(100), Some(at(200))).unwrap();
        for (split, expected) in [
            (at(99), WorklogSplitError::AtOrBeforeStart),
            (at(100), WorklogSplitError::AtOrBeforeStart),
            (at(200), WorklogSplitError::AtOrAfterEnd),
            (at(201), WorklogSplitError::AtOrAfterEnd),
        ] {
            assert_eq!(
                completed.split_at(split, worklog_id(2), at(300), None),
                Err(expected)
            );
        }
        assert!(
            completed
                .split_at(at(101), worklog_id(2), at(300), None)
                .is_ok()
        );
        assert!(
            completed
                .split_at(at(199), worklog_id(2), at(300), None)
                .is_ok()
        );
    }

    #[test]
    fn split_of_an_active_worklog_must_be_earlier_than_occurred_at() {
        let active = Worklog::begin(worklog_id(1), task_id(1), at(100));
        for occurred_at in [at(150), at(149)] {
            assert_eq!(
                active.split_at(at(150), worklog_id(2), occurred_at, None),
                Err(WorklogSplitError::NotBeforeOccurredAt)
            );
        }
        assert_eq!(
            active.split_at(at(100), worklog_id(2), at(200), None),
            Err(WorklogSplitError::AtOrBeforeStart)
        );
    }

    #[test]
    fn split_moves_only_the_chosen_half() {
        let active = Worklog::begin(worklog_id(1), task_id(1), at(100));
        let movement = |half| {
            Some(WorklogSplitMove {
                half,
                destination_task_id: task_id(2),
            })
        };
        let (earlier, later) = active
            .split_at(
                at(150),
                worklog_id(2),
                at(200),
                movement(WorklogSplitHalf::Earlier),
            )
            .unwrap();
        assert_eq!(
            (earlier.task_id(), later.task_id()),
            (task_id(2), task_id(1))
        );
        let (earlier, later) = active
            .split_at(
                at(150),
                worklog_id(2),
                at(200),
                movement(WorklogSplitHalf::Later),
            )
            .unwrap();
        assert_eq!(
            (earlier.task_id(), later.task_id()),
            (task_id(1), task_id(2))
        );
        assert!(later.is_active());
    }

    #[test]
    fn split_rejects_a_later_half_that_reuses_the_identity() {
        let completed = Worklog::new(worklog_id(1), task_id(1), at(100), Some(at(200))).unwrap();
        assert_eq!(
            completed.split_at(at(150), worklog_id(1), at(300), None),
            Err(WorklogSplitError::LaterIdUnchanged)
        );
    }

    #[test]
    fn split_rejects_moving_a_half_to_the_current_task() {
        let completed = Worklog::new(worklog_id(1), task_id(1), at(100), Some(at(200))).unwrap();
        assert_eq!(
            completed.split_at(
                at(150),
                worklog_id(2),
                at(300),
                Some(WorklogSplitMove {
                    half: WorklogSplitHalf::Later,
                    destination_task_id: task_id(1),
                }),
            ),
            Err(WorklogSplitError::DestinationUnchanged)
        );
    }

    #[test]
    fn correction_cannot_change_active_or_completed_shape() {
        let active = Worklog::begin(worklog_id(1), task_id(1), at(100));
        assert_eq!(
            active.corrected(WorklogTimes::new(at(100), Some(at(200))), at(300)),
            Err(WorklogCorrectionError::CompletionStateChanged)
        );

        let completed = Worklog::new(worklog_id(2), task_id(1), at(100), Some(at(200))).unwrap();
        assert_eq!(
            completed.corrected(WorklogTimes::new(at(100), None), at(300)),
            Err(WorklogCorrectionError::CompletionStateChanged)
        );
    }

    #[test]
    fn correction_accepts_end_equal_to_occurred_at() {
        let occurred_at = at(300);
        let completed = Worklog::new(worklog_id(1), task_id(1), at(100), Some(at(200))).unwrap();

        let corrected = completed
            .corrected(WorklogTimes::new(at(299), Some(occurred_at)), occurred_at)
            .unwrap();

        assert_eq!(corrected.start(), at(299));
        assert_eq!(corrected.end(), Some(occurred_at));
    }

    #[test]
    fn correction_rejects_each_future_timestamp() {
        let active = Worklog::begin(worklog_id(1), task_id(1), at(100));
        assert_eq!(
            active.corrected(WorklogTimes::new(at(301), None), at(300)),
            Err(WorklogCorrectionError::StartAfterOccurredAt)
        );

        let completed = Worklog::new(worklog_id(2), task_id(1), at(100), Some(at(200))).unwrap();
        assert_eq!(
            completed.corrected(WorklogTimes::new(at(301), Some(at(302))), at(300)),
            Err(WorklogCorrectionError::StartAfterOccurredAt)
        );
        assert_eq!(
            completed.corrected(WorklogTimes::new(at(100), Some(at(301))), at(300)),
            Err(WorklogCorrectionError::EndAfterOccurredAt)
        );
    }

    #[test]
    fn active_stop_rejects_start_and_accepts_later_instants() {
        let active = ActiveWorklog::begin(worklog_id(1), task_id(2), at(100));
        assert_eq!(active.id(), worklog_id(1));
        assert_eq!(active.task_id(), task_id(2));
        assert_eq!(active.start(), at(100));
        assert_eq!(
            active.clone().stop(at(100)),
            Err(crate::tracking::TrackingError::StopAtStart {
                worklog_id: active.id(),
                start: at(100)
            })
        );
        let stopped = active.stop(at(150)).unwrap();
        assert_eq!(stopped.end(), Some(at(150)));
    }

    /// A worklog of task 1 within the first 40 seconds, so that two of them
    /// often touch or overlap. One in five is active.
    fn short_worklogs(tag: u32) -> impl Strategy<Value = Worklog> {
        (0..20_i64, prop::option::weighted(0.8, 1..20_i64)).prop_map(move |(start, seconds)| {
            let end = seconds.map(|seconds| at(start + seconds));
            Worklog::new(worklog_id(tag), task_id(1), at(start), end).unwrap()
        })
    }

    /// Whether the worklog covers the second that starts at `second`.
    fn covers(worklog: &Worklog, second: i64) -> bool {
        worklog.start() <= at(second) && worklog.end().is_none_or(|end| at(second) < end)
    }

    /// Any instant after the earliest one, half of them within a second of the
    /// limit.
    fn new_times() -> impl Strategy<Value = Timestamp> {
        const SECOND: i64 = 1_000_000;
        prop_oneof![
            Timestamp::MIN.as_microsecond() + 1..=Timestamp::MAX.as_microsecond(),
            -SECOND..=SECOND,
        ]
        .prop_map(|microseconds| Timestamp::from_microsecond(microseconds).unwrap())
    }

    proptest! {
        /// The stored worklogs start at the earliest instant, so only the limit
        /// can refuse a new time.
        #[test]
        fn every_write_refuses_exactly_the_times_before_1970(new_time in new_times()) {
            let refused = new_time < Timestamp::UNIX_EPOCH;
            let expected = if refused { Err(TimeTooEarly) } else { Ok(()) };
            let stored = Worklog::begin(worklog_id(1), task_id(1), Timestamp::MIN);
            prop_assert_eq!(
                stored
                    .corrected(WorklogTimes::new(new_time, None), Timestamp::MAX)
                    .map(|_| ()),
                expected.map_err(WorklogCorrectionError::from)
            );
            // An end in the year 26 precedes a start in this century, and the
            // message must still name the year.
            let early_end = WorklogTimes::new(Timestamp::MIN, Some(at(0)))
                .validate_correction(WorklogTimes::new(at(0), Some(new_time)), Timestamp::MAX);
            prop_assert_eq!(
                early_end == Err(WorklogCorrectionError::TooEarly(TimeTooEarly)),
                refused
            );
            prop_assert_eq!(
                stored
                    .split_at(new_time, worklog_id(2), Timestamp::MAX, None)
                    .map(|_| ()),
                expected.map_err(WorklogSplitError::from)
            );
            let other = Task::create(task_id(2), TaskName::new("other").unwrap(), at(0));
            let expected = expected.map_err(TrackingError::from);
            let running = Tracker::resume(stored).unwrap();
            prop_assert_eq!(running.clone().stop(new_time).map(|_| ()), expected.clone());
            prop_assert_eq!(
                running.clone().switch(&other, worklog_id(2), new_time).map(|_| ()),
                expected.clone()
            );
            prop_assert_eq!(
                Tracker::idle().start(&other, worklog_id(2), new_time).map(|_| ()),
                expected
            );
        }

        #[test]
        fn worklogs_overlap_exactly_when_they_share_a_second(
            first in short_worklogs(1),
            second in short_worklogs(2),
        ) {
            let shared = (0..40).any(|time| covers(&first, time) && covers(&second, time));
            prop_assert_eq!(first.overlaps(&second), shared);
            prop_assert_eq!(second.overlaps(&first), shared);
        }

        #[test]
        fn split_halves_cover_the_worklog_without_an_overlap(
            worklog in short_worklogs(1),
            split in 0..40_i64,
            occurred_at in 0..40_i64,
        ) {
            let halves = worklog.split_at(at(split), worklog_id(2), at(occurred_at), None);
            let inside = worklog.start() < at(split) && covers(&worklog, split);
            let passed = !worklog.is_active() || split < occurred_at;
            prop_assert_eq!(halves.is_ok(), inside && passed);
            if let Ok((earlier, later)) = halves {
                prop_assert!(!earlier.overlaps(&later));
                for time in 0..40 {
                    prop_assert_eq!(
                        covers(&earlier, time) || covers(&later, time),
                        covers(&worklog, time)
                    );
                }
            }
        }
    }
}
