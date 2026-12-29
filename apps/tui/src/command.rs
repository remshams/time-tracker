//! Commands crossing from key handling into the event loop.
//!
//! The wrapper carries one screen-owned payload, the global quit request or the
//! request to show or hide the key list.
//! [`crate::app::AppState::handle_command`] dispatches a payload only when its
//! screen is active, so the single mismatch guard is the boundary between
//! active and dormant state.

use crate::screens::{AllWorklogsCommand, ReportCommand, TaskListCommand, WorklogHistoryCommand};

/// A command accepted by the event loop.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum Command {
    /// A command owned by the task-list screen.
    TaskList(TaskListCommand),
    /// A command owned by the worklog-history screen.
    WorklogHistory(WorklogHistoryCommand),
    AllWorklogs(AllWorklogsCommand),
    Reports(ReportCommand),
    /// Show or hide the list of keys over the current screen.
    ToggleHelp,
    /// Leave the application without changing active tracking.
    Quit,
}
