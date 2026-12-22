//! Backend-neutral persistence ports.
//!
//! Implementations return task rows in identifier order and a task's worklog
//! history as bounded pages ordered by start descending, then identifier.
//! They enforce one active worklog, require a completed worklog to end after
//! it starts, reject worklogs on archived tasks, and reject archiving the
//! active task. Unarchiving a task is non-destructive and must not discard
//! its worklogs. A switch must stop the old worklog and start the new one
//! atomically. Every worklog write rejects overlaps on the same task.
//! Intervals are half-open, so touching is allowed, and different tasks may
//! overlap. Worklog corrections use exact timestamp compare-and-swap and
//! preserve identity, task, and active or completed state. Completed worklog
//! deletion uses an exact match on identity, task, start, and end; active
//! worklogs cannot be deleted. A move uses the same exact match and changes
//! only the task. A split uses the same exact match, shortens the stored
//! worklog to its earlier half and inserts the later half in one
//! transaction. The task-list read model carries each task's latest
//! worklog start as a per-task `MAX(start)` aggregate, without loading full
//! worklogs. The range read returns every worklog that overlaps a half-open
//! time range, across all tasks, with its task. Daily notes are keyed by task
//! and local date and are written only while the stored text still matches
//! the reviewed text. Project names are unique ignoring case, also among
//! archived projects. A task is created in or moved into only a project that
//! exists and is not archived, and a move checks the reviewed project.

use jiff::Timestamp;
use tracker_domain::{
    DailyNote, DailyNoteText, InactivityPeriod, NoteDate, Project, ProjectId, ProjectName, Task,
    TaskId, TaskName, Worklog, WorklogId, WorklogTimes,
};

use crate::{
    GlobalWorklogCursor, GlobalWorklogPage, ReportRow, TaskListItem, TaskWorklog, WorklogCursor,
    WorklogPage,
};

/// A persistence failure that application callers can handle without knowing
/// which backend produced it.
#[derive(Debug, Clone, PartialEq, Eq, thiserror::Error)]
pub enum RepositoryError {
    #[error("task {id} not found")]
    TaskNotFound { id: TaskId },
    #[error("task {id} changed since it was read")]
    TaskChanged { id: TaskId },
    #[error("worklog {id} not found")]
    WorklogNotFound { id: WorklogId },
    #[error("worklog {id} is already stopped")]
    WorklogAlreadyStopped { id: WorklogId },
    #[error("worklog {id} changed since it was read")]
    WorklogChanged { id: WorklogId },
    #[error("worklog {id} is active and cannot be deleted")]
    WorklogIsActive { id: WorklogId },
    #[error("worklog history for task {task_id} changed since this page was read")]
    WorklogHistoryChanged { task_id: TaskId },
    #[error("global worklog history changed since this page was read")]
    GlobalWorklogHistoryChanged,
    #[error("worklog {id} overlaps another worklog for the same task")]
    SameTaskWorklogOverlap { id: WorklogId },
    #[error("worklog {id} already exists")]
    WorklogAlreadyExists { id: WorklogId },
    #[error("task {id} already exists")]
    TaskAlreadyExists { id: TaskId },
    #[error("another worklog is already active")]
    ActiveWorklogExists,
    #[error("task {id} is archived and cannot receive worklogs")]
    TaskArchived { id: TaskId },
    #[error("task {id} has an active worklog and cannot be archived")]
    TaskIsActive { id: TaskId },
    #[error("inactive task candidates changed since preview")]
    InactiveTaskCandidatesChanged,
    #[error("daily note for task {task_id} on {date} changed since it was read")]
    DailyNoteChanged { task_id: TaskId, date: NoteDate },
    #[error("project {id} not found")]
    ProjectNotFound { id: ProjectId },
    #[error("project {id} changed since it was read")]
    ProjectChanged { id: ProjectId },
    #[error("project {id} already has this name")]
    ProjectNameTaken { id: ProjectId },
    #[error("project {id} is archived")]
    ProjectArchived { id: ProjectId },
    #[error("{message}")]
    Constraint { message: String },
    #[error("stored data is invalid: {field}")]
    CorruptData { field: &'static str },
    #[error("{message}")]
    Backend { message: String },
    #[error("report duration exceeds the supported range")]
    ReportDurationOverflow,
}

/// Active tracking and its task metadata from the same backend read.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ActiveTrackingRead {
    pub active_worklog: Option<Worklog>,
    pub active_task_item: Option<TaskListItem>,
}

/// Preview candidates and active tracking from one backend read.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct InactiveTaskPreviewRead {
    pub tasks: Vec<Task>,
    pub tracking: ActiveTrackingRead,
}

/// Bulk archive rows and active tracking read before its transaction commits.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct InactiveTaskArchive {
    pub tasks: Vec<Task>,
    pub tracking: ActiveTrackingRead,
}

/// Report totals and active tracking from one backend read.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ReportRead {
    pub rows: Vec<ReportRow>,
    pub tracking: ActiveTrackingRead,
}

/// Task-list items, the active worklog and every project from one backend
/// read, so each task's project is in `projects`.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct TaskListRead {
    pub items: Vec<TaskListItem>,
    pub active_worklog: Option<Worklog>,
    pub projects: Vec<Project>,
}

/// Task-list items, report totals, the active worklog and every project from
/// one backend read.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct TaskListReportRead {
    pub items: Vec<TaskListItem>,
    pub rows: Vec<ReportRow>,
    pub active_worklog: Option<Worklog>,
    pub projects: Vec<Project>,
}

/// The worklogs of a range with their tasks, and every project, from one
/// backend read.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct WorklogRangeRead {
    pub worklogs: Vec<TaskWorklog>,
    pub projects: Vec<Project>,
}

/// The committed result of a worklog correction.
///
/// These values come from the correction transaction. The application must
/// adopt them instead of issuing a post-commit read that could observe a later
/// writer and misreport the committed correction as a failure.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct WorklogCorrection {
    pub worklog: Worklog,
    pub task_latest_work_start: Option<Timestamp>,
    pub active_worklog: Option<Worklog>,
    pub active_task_latest_work_start: Option<Timestamp>,
}

/// The committed result of deleting a completed worklog.
///
/// The latest-work aggregate comes from the delete transaction. Callers must
/// adopt it rather than issue a post-commit read.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct WorklogDeletion {
    pub worklog: Worklog,
    pub task_latest_work_start: Option<Timestamp>,
}

/// The committed result of moving a worklog to another task.
///
/// The aggregate values and active row come from the move transaction. The
/// application adopts them without a post-commit read, which would otherwise
/// race another writer.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct WorklogMove {
    pub worklog: Worklog,
    pub source_task_latest_work_start: Option<Timestamp>,
    pub destination_task_latest_work_start: Option<Timestamp>,
    pub active_worklog: Option<Worklog>,
    pub active_task_latest_work_start: Option<Timestamp>,
}

/// The aggregates and active row a committed split leaves behind.
///
/// They come from the split transaction, so the application adopts them
/// without a post-commit read. The halves are the ones the caller passed in.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct WorklogSplit {
    pub earlier_task_latest_work_start: Option<Timestamp>,
    pub later_task_latest_work_start: Option<Timestamp>,
    pub active_worklog: Option<Worklog>,
    pub active_task_latest_work_start: Option<Timestamp>,
}

/// Persistence contract for the application and its repository test adapters.
pub trait TrackerRepository {
    /// Reads one task and its latest-work aggregate without loading the catalog.
    fn load_task_item(&self, id: TaskId) -> Result<Option<TaskListItem>, RepositoryError>;

    /// Stores a new task. A task in a missing or archived project fails
    /// with `ProjectNotFound` or `ProjectArchived` and stores nothing.
    fn create_task(&self, task: Task) -> Result<(), RepositoryError>;

    /// Moves the task to `project_id`, or out of any project for `None`,
    /// only while its stored project equals the reviewed
    /// `expected_project_id`. The target project must exist and not be
    /// archived. Returns the stored task.
    fn compare_and_move_task_to_project(
        &self,
        id: TaskId,
        expected_project_id: Option<ProjectId>,
        project_id: Option<ProjectId>,
        occurred_at: Timestamp,
    ) -> Result<Task, RepositoryError>;

    /// Reads task-list aggregates, global active tracking and every project,
    /// archived ones included, in one coherent backend snapshot.
    fn load_task_tracking_resources(&self) -> Result<TaskListRead, RepositoryError>;

    fn rename_task(
        &self,
        id: TaskId,
        name: TaskName,
        occurred_at: Timestamp,
    ) -> Result<Task, RepositoryError>;
    fn archive_task(&self, id: TaskId, occurred_at: Timestamp) -> Result<Task, RepositoryError>;
    /// Renames only while the stored name matches the reviewed name.
    fn compare_and_rename_task(
        &self,
        id: TaskId,
        expected_name: &TaskName,
        name: TaskName,
        occurred_at: Timestamp,
    ) -> Result<Task, RepositoryError>;

    /// Checks the reviewed name and archives under the same write lock.
    fn compare_and_archive_task(
        &self,
        id: TaskId,
        expected_name: &TaskName,
        occurred_at: Timestamp,
    ) -> Result<Task, RepositoryError>;

    /// Restores a task while preserving its name and worklogs, returning the persisted task.
    fn unarchive_task(&self, id: TaskId, occurred_at: Timestamp) -> Result<Task, RepositoryError>;

    /// Reads eligible tasks and active tracking from one backend transaction.
    fn preview_inactive_tasks_with_period(
        &self,
        as_of: Timestamp,
        period: InactivityPeriod,
    ) -> Result<InactiveTaskPreviewRead, RepositoryError>;

    /// Rechecks the exact eligible identifier set and archives it under the
    /// same write lock.
    fn archive_inactive_tasks_with_period(
        &self,
        expected_ids: &[TaskId],
        as_of: Timestamp,
        period: InactivityPeriod,
    ) -> Result<InactiveTaskArchive, RepositoryError>;

    fn find_worklog(&self, id: WorklogId) -> Result<Option<Worklog>, RepositoryError>;

    /// Atomically moves a worklog when its task and timestamps exactly match
    /// the caller's expected values.
    fn compare_and_move_worklog(
        &self,
        id: WorklogId,
        expected_source_task_id: TaskId,
        expected: WorklogTimes,
        destination_task_id: TaskId,
    ) -> Result<WorklogMove, RepositoryError>;

    /// Atomically replaces the stored worklog with `earlier` and inserts
    /// `later` when the stored task and timestamps exactly match the caller's
    /// expected values. `earlier` carries the stored worklog's identity.
    fn compare_and_split_worklog(
        &self,
        expected_task_id: TaskId,
        expected: WorklogTimes,
        earlier: &Worklog,
        later: &Worklog,
    ) -> Result<WorklogSplit, RepositoryError>;

    /// Atomically replaces a worklog's timestamps when its stored timestamps
    /// exactly match `expected`.
    fn compare_and_set_worklog_times(
        &self,
        id: WorklogId,
        expected: WorklogTimes,
        replacement: WorklogTimes,
    ) -> Result<WorklogCorrection, RepositoryError>;

    /// Atomically deletes a completed worklog when its task and timestamps
    /// exactly match the caller's expected values.
    fn compare_and_delete_completed_worklog(
        &self,
        id: WorklogId,
        expected_task_id: TaskId,
        expected: WorklogTimes,
    ) -> Result<WorklogDeletion, RepositoryError>;

    /// One bounded page of task history plus only the page-adoption state
    /// from the same read transaction. A continuation cursor becomes invalid
    /// when another client changes an existing row's start time.
    fn worklog_page(
        &self,
        task_id: TaskId,
        after: Option<&WorklogCursor>,
    ) -> Result<WorklogPage, RepositoryError>;

    /// Returns one global page and tracker state from one backend snapshot.
    /// A cursor becomes stale after any committed worklog write.
    fn global_worklog_page(
        &self,
        after: Option<&GlobalWorklogCursor>,
    ) -> Result<GlobalWorklogPage, RepositoryError>;

    /// Reads every worklog that overlaps `[from, to)` with its task, and
    /// every project, in one snapshot: a worklog that starts before `to` and
    /// has no end or ends after `from`. Archived tasks and the running
    /// worklog are included. Ordered by start, then worklog ID. An empty or
    /// reversed range reads no worklogs.
    fn worklogs_in_range(
        &self,
        from: Timestamp,
        to: Timestamp,
    ) -> Result<WorklogRangeRead, RepositoryError>;

    /// Reads only the global active worklog.
    fn active_worklog(&self) -> Result<Option<Worklog>, RepositoryError>;

    fn insert_worklog(&self, worklog: &Worklog) -> Result<(), RepositoryError>;
    /// Stops the active worklog only when its stored start still matches
    /// `expected_start`.
    fn stop_worklog(
        &self,
        id: WorklogId,
        expected_start: Timestamp,
        end: Timestamp,
    ) -> Result<Worklog, RepositoryError>;
    /// Stops the active worklog only when its stored start still matches
    /// `expected_start`, then creates `next` in the same transaction.
    fn switch_worklog(
        &self,
        id: WorklogId,
        expected_start: Timestamp,
        stop_at: Timestamp,
        next: &Worklog,
    ) -> Result<(), RepositoryError>;

    /// Reads the task list, totals, and the active worklog under one backend
    /// transaction for the task-list totals workflow.
    fn task_list_report_read(
        &self,
        start: Timestamp,
        end: Timestamp,
        now: Timestamp,
    ) -> Result<TaskListReportRead, RepositoryError>;

    /// Returns positive task totals and tracker state from one read snapshot.
    /// Open worklogs end at `now` for the report calculation.
    fn report_read(
        &self,
        start: Timestamp,
        end: Timestamp,
        now: Timestamp,
    ) -> Result<ReportRead, RepositoryError>;

    /// Reads every note stored for the day, ordered by task identifier.
    fn daily_notes(&self, date: NoteDate) -> Result<Vec<DailyNote>, RepositoryError>;

    /// Stores `text` as the task's note for the day, or deletes the note when
    /// `text` is `None`, only while the stored text still equals `expected`.
    /// `None` expects no stored note. Writing the stored text again changes
    /// nothing. Returns the note as stored afterwards.
    fn compare_and_set_daily_note(
        &self,
        task_id: TaskId,
        date: NoteDate,
        expected: Option<&DailyNoteText>,
        text: Option<&DailyNoteText>,
        occurred_at: Timestamp,
    ) -> Result<Option<DailyNote>, RepositoryError>;

    /// Stores a new project unless another one has a matching name.
    fn create_project(&self, project: &Project) -> Result<(), RepositoryError>;

    /// Renames only while the stored name equals the reviewed name and no
    /// other project has a matching name.
    fn compare_and_rename_project(
        &self,
        id: ProjectId,
        expected_name: &ProjectName,
        name: ProjectName,
        occurred_at: Timestamp,
    ) -> Result<Project, RepositoryError>;
}
