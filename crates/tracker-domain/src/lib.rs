//! Domain model for the Time Tracker.
//!
//! This crate holds tasks, worklogs, tracking state, identifiers, and domain
//! invariants. It has no application, presentation, storage, or transport code.

mod ids;
mod inactivity;
mod task;
mod tracking;
mod worklog;

pub use ids::{TaskId, WorklogId};
pub use inactivity::{InactivityPeriod, InactivityPeriodError};
pub use task::{Task, TaskError, TaskName, TaskNameError};
pub use tracking::{SwitchedWorklogs, Tracker, TrackingError, TrackingState};
pub use worklog::{
    ActiveWorklog, Worklog, WorklogCorrectionError, WorklogError, WorklogMoveError,
    WorklogSplitError, WorklogSplitHalf, WorklogSplitMove, WorklogTimes,
};
