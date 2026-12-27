//! Domain model for the Time Tracker.
//!
//! This crate holds tasks, projects, worklogs, tracking state, daily notes, identifiers,
//! and domain invariants. It has no application, presentation, storage, or transport code.

pub mod calendar;
mod daily_note;
mod ids;
mod inactivity;
mod project;
mod task;
mod tracking;
mod worklog;

pub use daily_note::{DailyNote, DailyNoteText, DailyNoteTextError, NoteDate, NoteDateError};
pub use ids::{ProjectId, TaskId, WorklogId};
pub use inactivity::{InactivityPeriod, InactivityPeriodError};
pub use project::{Project, ProjectError, ProjectName, ProjectNameError};
pub use task::{Task, TaskError, TaskName, TaskNameError};
pub use tracking::{SwitchedWorklogs, Tracker, TrackingError, TrackingState};
pub use worklog::{
    ActiveWorklog, TimeTooEarly, Worklog, WorklogCorrectionError, WorklogError, WorklogMoveError,
    WorklogSplitError, WorklogSplitHalf, WorklogSplitMove, WorklogTimes,
};
