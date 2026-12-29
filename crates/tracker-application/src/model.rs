//! Application read models and successful tracking outcomes.

use jiff::{SignedDuration, Timestamp};
use tracker_domain::{ActiveWorklog, ProjectId, Task, TaskId, Worklog, WorklogId};

/// How the task list is ordered.
///
/// The ordering rules live here once, backend-neutral, per ADR 0002:
/// recently worked puts the latest worklog start first and tasks without
/// worklogs last; the alternatives are newest-first by `updated_at` and by
/// `created_at`. Every ordering ends in a deterministic `TaskId` ascending
/// tie-break.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub enum TaskOrdering {
    /// Latest worklog start descending, tasks without worklogs last, then
    /// `created_at` descending, then `TaskId` ascending. The default.
    #[default]
    RecentlyWorked,
    /// `updated_at` descending, then `created_at` descending, then `TaskId`
    /// ascending.
    RecentlyUpdated,
    /// `created_at` descending, then `TaskId` ascending.
    RecentlyCreated,
}

impl TaskOrdering {
    /// Sorts task-list items in place by this ordering, exactly per ADR 0002.
    pub fn sort_items(self, items: &mut [TaskListItem]) {
        match self {
            TaskOrdering::RecentlyWorked => items.sort_by(|a, b| {
                b.latest_work_start
                    .cmp(&a.latest_work_start)
                    .then_with(|| b.task.created_at().cmp(&a.task.created_at()))
                    .then_with(|| a.task.id().cmp(&b.task.id()))
            }),
            TaskOrdering::RecentlyUpdated => items.sort_by(|a, b| {
                b.task
                    .updated_at()
                    .cmp(&a.task.updated_at())
                    .then_with(|| b.task.created_at().cmp(&a.task.created_at()))
                    .then_with(|| a.task.id().cmp(&b.task.id()))
            }),
            TaskOrdering::RecentlyCreated => items.sort_by(|a, b| {
                b.task
                    .created_at()
                    .cmp(&a.task.created_at())
                    .then_with(|| a.task.id().cmp(&b.task.id()))
            }),
        };
    }
}

/// One row of the task-list read model: the task plus its latest worklog
/// start, or `None` when the task has no worklogs.
///
/// The latest work start is derived, never stored on the task, so it stays
/// correct no matter which client wrote the worklog.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct TaskListItem {
    pub task: Task,
    pub latest_work_start: Option<Timestamp>,
}

/// The project that a search for active tasks is limited to (ADR 0075).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum SearchedProject {
    /// No project is picked, so a task is also found through its project's name.
    Any,
    /// Only the tasks of this project, or those without one for `None`. Only
    /// their own names count, because the project is known already.
    Only(Option<ProjectId>),
}

/// An eligible destination for moving an existing worklog.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct MoveCandidate {
    pub id: TaskId,
    pub name: String,
}

/// One task's time inside the requested report interval.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ReportRow {
    pub task: Task,
    pub duration: SignedDuration,
}

/// Positive task totals and their combined duration.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ReportTotals {
    pub rows: Vec<ReportRow>,
    pub total: SignedDuration,
}

/// A worklog and the task it belongs to, read together.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct TaskWorklog {
    pub task: Task,
    pub worklog: Worklog,
}

/// How many worklogs one history page carries.
///
/// The size is an application constant, not a caller argument, so no caller
/// can request an unbounded page.
pub const WORKLOG_PAGE_SIZE: usize = 50;

/// The last worklog and task history revision used to fetch the next page.
///
/// Storage resolves the worklog's start in the same read transaction as the
/// revision check and page query. History uses start descending, then ID
/// ascending, even when a corrected start differs from UUID creation order.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct WorklogCursor {
    /// The identifier of the page's last worklog.
    pub id: WorklogId,
    /// The task history ordering revision that produced this cursor.
    pub revision: i64,
}

/// The bounded state read with one worklog-history page.
///
/// This contains only the aggregates that page adoption can change: the
/// requested task and, when tracking is active, the active task. It avoids
/// materializing every task and worklog aggregate for each history page.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct WorklogPageAdoption {
    /// The requested task's authoritative latest worklog start.
    pub requested_task_latest_work_start: Option<Timestamp>,
    /// The global active worklog, if one exists.
    pub active_worklog: Option<Worklog>,
    /// The active task's authoritative latest worklog start. It is present
    /// when `active_worklog` is present, including when it is the requested
    /// task.
    pub active_task_latest_work_start: Option<Timestamp>,
}

/// One bounded page of a task's worklog history.
///
/// Worklogs appear in history order: start descending, then `WorklogId`
/// ascending. Active worklogs are part of the history. `adoption` comes from
/// the same backend read as the page. A `next_cursor` of `None` means the page
/// reached the end of the history; it does not mean the page was full.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct WorklogPage {
    /// The worklogs of this page, in history order.
    pub worklogs: Vec<Worklog>,
    /// Local aggregate and tracking adoption state from the page transaction.
    /// Independent remote pages carry no adoption state.
    pub adoption: Option<WorklogPageAdoption>,
    /// The cursor to pass for the next page, or `None` at the end of the
    /// history.
    pub next_cursor: Option<WorklogCursor>,
}

/// Last worklog and ordering revision for the global worklog feed.
///
/// Storage resolves the anchor in the page read transaction. A missing
/// anchor or changed revision requires a fresh first page.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct GlobalWorklogCursor {
    /// The identifier of the page's last worklog.
    pub id: WorklogId,
    /// Any committed worklog write changes this revision.
    pub revision: i64,
}

/// One page of worklogs across active and archived tasks.
///
/// Rows are ordered by start descending, then `WorklogId` ascending. The
/// task metadata and active tracking come from the same backend read as the page.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct GlobalWorklogPage {
    pub worklogs: Vec<Worklog>,
    /// Metadata for the distinct tasks represented on this bounded page.
    pub task_items: Vec<TaskListItem>,
    pub tracking: Option<crate::ActiveTrackingRead>,
    pub next_cursor: Option<GlobalWorklogCursor>,
}

/// The result of making one task active.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum SetActiveTaskOutcome {
    Started { worklog: Worklog },
    Switched { stopped: Worklog, started: Worklog },
    AlreadyActive { worklog: ActiveWorklog },
}

/// The result of making the tracker idle.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum ClearActiveTaskOutcome {
    Stopped { worklog: Worklog },
    AlreadyIdle,
}
