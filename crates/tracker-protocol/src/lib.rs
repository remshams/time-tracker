//! Versioned JSON messages shared by the server and remote client.

pub mod timestamp;

use jiff::Timestamp;
use serde::{Deserialize, Serialize};
use tracker_application::{
    GlobalWorklogCursor, GlobalWorklogPage, ReportTotals, TaskListItem, TaskWorklog, WorklogCursor,
    WorklogPage,
};
use tracker_domain::{DailyNote, Project, Task, Worklog, WorklogId, WorklogSplitHalf};

pub const VERSION: u32 = 7;

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
#[serde(deny_unknown_fields)]
pub struct HealthDto {
    pub status: String,
    pub protocol_version: u32,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
#[serde(deny_unknown_fields)]
pub struct TaskDto {
    pub id: String,
    pub name: String,
    /// The task's project, or null without one. The reads that return a
    /// task list also return every project.
    pub project_id: Option<String>,
    pub archived: bool,
    #[serde(with = "timestamp::serde_text")]
    pub created_at: Timestamp,
    #[serde(with = "timestamp::serde_text")]
    pub updated_at: Timestamp,
    #[serde(default, with = "timestamp::optional_serde_text")]
    pub latest_work_start: Option<Timestamp>,
}

impl From<&Task> for TaskDto {
    fn from(task: &Task) -> Self {
        Self {
            id: task.id().to_string(),
            name: task.name().as_str().to_owned(),
            project_id: task.project_id().map(|id| id.to_string()),
            archived: task.is_archived(),
            created_at: task.created_at(),
            updated_at: task.updated_at(),
            latest_work_start: None,
        }
    }
}

impl From<&TaskListItem> for TaskDto {
    fn from(item: &TaskListItem) -> Self {
        Self {
            latest_work_start: item.latest_work_start,
            ..Self::from(&item.task)
        }
    }
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
#[serde(deny_unknown_fields)]
pub struct ProjectDto {
    pub id: String,
    pub name: String,
    pub archived: bool,
    #[serde(with = "timestamp::serde_text")]
    pub created_at: Timestamp,
    #[serde(with = "timestamp::serde_text")]
    pub updated_at: Timestamp,
}

impl From<&Project> for ProjectDto {
    fn from(project: &Project) -> Self {
        Self {
            id: project.id().to_string(),
            name: project.name().as_str().to_owned(),
            archived: project.is_archived(),
            created_at: project.created_at(),
            updated_at: project.updated_at(),
        }
    }
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
#[serde(deny_unknown_fields)]
pub struct TaskResourceDto {
    pub task: TaskDto,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
#[serde(deny_unknown_fields)]
pub struct TrackingDto {
    pub active_worklog: Option<WorklogDto>,
}

/// Task catalog, active tracking and every project, archived ones and those
/// without tasks included, captured in one database read transaction.
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
#[serde(deny_unknown_fields)]
pub struct TaskListStateDto {
    pub tasks: Vec<TaskDto>,
    pub active_worklog: Option<WorklogDto>,
    pub projects: Vec<ProjectDto>,
}

/// Task-list state, every project and interval totals captured in one
/// database read transaction.
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
#[serde(deny_unknown_fields)]
pub struct DailyOverviewDto {
    pub tasks: Vec<TaskDto>,
    pub active_worklog: Option<WorklogDto>,
    pub projects: Vec<ProjectDto>,
    #[serde(flatten)]
    pub totals: ReportDto,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
#[serde(deny_unknown_fields)]
pub struct WorklogDto {
    pub id: String,
    pub task_id: String,
    #[serde(with = "timestamp::serde_text")]
    pub start: Timestamp,
    #[serde(default, with = "timestamp::optional_serde_text")]
    pub end: Option<Timestamp>,
}

impl From<&Worklog> for WorklogDto {
    fn from(worklog: &Worklog) -> Self {
        Self {
            id: worklog.id().to_string(),
            task_id: worklog.task_id().to_string(),
            start: worklog.start(),
            end: worklog.end(),
        }
    }
}

/// Identifies a command so the server can replay its receipt when the client resends it.
/// Expected values in each command reject writes based on outdated items.
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
#[serde(deny_unknown_fields)]
pub struct WriteGuard {
    pub request_id: String,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
#[serde(deny_unknown_fields)]
pub struct InactiveTaskPreviewDto {
    #[serde(with = "timestamp::serde_text")]
    pub as_of: Timestamp,
    pub inactive_days: u32,
    pub count: usize,
    pub candidate_task_ids: Vec<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
#[serde(deny_unknown_fields)]
pub struct ArchiveInactiveTasksRequest {
    #[serde(with = "timestamp::serde_text")]
    pub as_of: Timestamp,
    pub inactive_days: u32,
    #[serde(flatten)]
    pub guard: WriteGuard,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
#[serde(deny_unknown_fields)]
pub struct CreateTaskRequest {
    pub task_id: String,
    pub name: String,
    /// The project to create the task in, or absent for none.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub project_id: Option<String>,
    #[serde(with = "timestamp::serde_text")]
    pub occurred_at: Timestamp,
    #[serde(flatten)]
    pub guard: WriteGuard,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
#[serde(tag = "action", rename_all = "snake_case", deny_unknown_fields)]
pub enum TaskChangeRequest {
    /// With `expected_name`, the server rejects the rename when the stored name differs.
    /// Without it, the server renames the task whatever its current name.
    Rename {
        #[serde(default, skip_serializing_if = "Option::is_none")]
        expected_name: Option<String>,
        name: String,
        #[serde(with = "timestamp::serde_text")]
        occurred_at: Timestamp,
        #[serde(flatten)]
        guard: WriteGuard,
    },
    /// With `expected_name`, the server rejects the archive when the stored name differs.
    /// Without it, the server archives the task whatever its current name.
    Archive {
        #[serde(default, skip_serializing_if = "Option::is_none")]
        expected_name: Option<String>,
        #[serde(with = "timestamp::serde_text")]
        occurred_at: Timestamp,
        #[serde(flatten)]
        guard: WriteGuard,
    },
    Restore {
        #[serde(with = "timestamp::serde_text")]
        occurred_at: Timestamp,
        #[serde(flatten)]
        guard: WriteGuard,
    },
    /// Moves the task to `project_id`, or out of its project when it is
    /// null. The server rejects the move when the stored project differs
    /// from `expected_project_id`, where null means "no project".
    MoveToProject {
        expected_project_id: Option<String>,
        project_id: Option<String>,
        #[serde(with = "timestamp::serde_text")]
        occurred_at: Timestamp,
        #[serde(flatten)]
        guard: WriteGuard,
    },
}

impl TaskChangeRequest {
    pub fn guard(&self) -> &WriteGuard {
        match self {
            Self::Rename { guard, .. }
            | Self::Archive { guard, .. }
            | Self::Restore { guard, .. }
            | Self::MoveToProject { guard, .. } => guard,
        }
    }
}

/// Creates a project with a client-chosen ID, as for tasks.
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
#[serde(deny_unknown_fields)]
pub struct CreateProjectRequest {
    pub project_id: String,
    pub name: String,
    #[serde(with = "timestamp::serde_text")]
    pub occurred_at: Timestamp,
    #[serde(flatten)]
    pub guard: WriteGuard,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
#[serde(tag = "action", rename_all = "snake_case", deny_unknown_fields)]
pub enum ProjectChangeRequest {
    /// The server rejects the rename when the stored name differs from
    /// `expected_name`.
    Rename {
        expected_name: String,
        name: String,
        #[serde(with = "timestamp::serde_text")]
        occurred_at: Timestamp,
        #[serde(flatten)]
        guard: WriteGuard,
    },
}

impl ProjectChangeRequest {
    pub fn guard(&self) -> &WriteGuard {
        match self {
            Self::Rename { guard, .. } => guard,
        }
    }
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
#[serde(deny_unknown_fields)]
pub struct SetTrackingRequest {
    pub task_id: Option<String>,
    pub worklog_id: Option<String>,
    pub expected_active: Option<String>,
    #[serde(with = "timestamp::serde_text")]
    pub occurred_at: Timestamp,
    #[serde(flatten)]
    pub guard: WriteGuard,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
#[serde(tag = "action", rename_all = "snake_case", deny_unknown_fields)]
pub enum WorklogChangeRequest {
    Move {
        expected_task_id: String,
        #[serde(with = "timestamp::serde_text")]
        expected_start: Timestamp,
        #[serde(default, with = "timestamp::optional_serde_text")]
        expected_end: Option<Timestamp>,
        destination_task_id: String,
        #[serde(flatten)]
        guard: WriteGuard,
    },
    Correct {
        #[serde(with = "timestamp::serde_text")]
        expected_start: Timestamp,
        #[serde(default, with = "timestamp::optional_serde_text")]
        expected_end: Option<Timestamp>,
        #[serde(with = "timestamp::serde_text")]
        replacement_start: Timestamp,
        #[serde(default, with = "timestamp::optional_serde_text")]
        replacement_end: Option<Timestamp>,
        #[serde(with = "timestamp::serde_text")]
        occurred_at: Timestamp,
        #[serde(flatten)]
        guard: WriteGuard,
    },
}

impl WorklogChangeRequest {
    pub fn guard(&self) -> &WriteGuard {
        match self {
            Self::Move { guard, .. } | Self::Correct { guard, .. } => guard,
        }
    }
}

/// The half of a split worklog that moves to another task.
#[derive(Debug, Clone, Copy, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "snake_case")]
pub enum WorklogSplitHalfDto {
    Earlier,
    Later,
}

impl From<WorklogSplitHalf> for WorklogSplitHalfDto {
    fn from(half: WorklogSplitHalf) -> Self {
        match half {
            WorklogSplitHalf::Earlier => Self::Earlier,
            WorklogSplitHalf::Later => Self::Later,
        }
    }
}

impl From<WorklogSplitHalfDto> for WorklogSplitHalf {
    fn from(half: WorklogSplitHalfDto) -> Self {
        match half {
            WorklogSplitHalfDto::Earlier => Self::Earlier,
            WorklogSplitHalfDto::Later => Self::Later,
        }
    }
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
#[serde(deny_unknown_fields)]
pub struct WorklogSplitMoveDto {
    pub half: WorklogSplitHalfDto,
    pub destination_task_id: String,
}

/// Splits a worklog at `split_at`. The earlier half keeps the worklog's ID and
/// the later half gets `later_worklog_id`. The server rejects the split when
/// the stored task or timestamps differ from the expected values.
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
#[serde(deny_unknown_fields)]
pub struct SplitWorklogRequest {
    pub expected_task_id: String,
    #[serde(with = "timestamp::serde_text")]
    pub expected_start: Timestamp,
    #[serde(default, with = "timestamp::optional_serde_text")]
    pub expected_end: Option<Timestamp>,
    #[serde(with = "timestamp::serde_text")]
    pub split_at: Timestamp,
    pub later_worklog_id: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub movement: Option<WorklogSplitMoveDto>,
    #[serde(with = "timestamp::serde_text")]
    pub occurred_at: Timestamp,
    #[serde(flatten)]
    pub guard: WriteGuard,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
#[serde(deny_unknown_fields)]
pub struct DeleteWorklogRequest {
    pub expected_task_id: String,
    #[serde(with = "timestamp::serde_text")]
    pub expected_start: Timestamp,
    #[serde(with = "timestamp::serde_text")]
    pub expected_end: Timestamp,
    #[serde(flatten)]
    pub guard: WriteGuard,
}

/// One task's note for the day of the enclosing read or write.
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
#[serde(deny_unknown_fields)]
pub struct DailyNoteDto {
    pub task_id: String,
    pub text: String,
}

impl From<&DailyNote> for DailyNoteDto {
    fn from(note: &DailyNote) -> Self {
        Self {
            task_id: note.task_id().to_string(),
            text: note.text().as_str().to_owned(),
        }
    }
}

/// Every worklog that overlaps the half-open range `[from, to)`, across all
/// tasks, ordered by start, then ID. `tasks` holds each task of those
/// worklogs once, archived tasks included, ordered by ID. `projects` holds
/// every project, read in the same transaction. The server echoes the bounds
/// it read at microsecond precision.
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
#[serde(deny_unknown_fields)]
pub struct WorklogRangeDto {
    #[serde(with = "timestamp::serde_text")]
    pub from: Timestamp,
    #[serde(with = "timestamp::serde_text")]
    pub to: Timestamp,
    pub tasks: Vec<TaskDto>,
    pub worklogs: Vec<WorklogDto>,
    pub projects: Vec<ProjectDto>,
}

impl WorklogRangeDto {
    pub fn from_rows(
        from: Timestamp,
        to: Timestamp,
        rows: &[TaskWorklog],
        projects: &[Project],
    ) -> Self {
        let tasks = rows
            .iter()
            .map(|row| (row.task.id(), TaskDto::from(&row.task)))
            .collect::<std::collections::BTreeMap<_, _>>();
        Self {
            from,
            to,
            tasks: tasks.into_values().collect(),
            worklogs: rows
                .iter()
                .map(|row| WorklogDto::from(&row.worklog))
                .collect(),
            projects: projects.iter().map(ProjectDto::from).collect(),
        }
    }
}

/// Every note stored for one local date, `YYYY-MM-DD`, ordered by task ID.
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
#[serde(deny_unknown_fields)]
pub struct DailyNotesDto {
    pub date: String,
    pub notes: Vec<DailyNoteDto>,
}

/// Stores `text` as the task's note for the date in the route. Empty text
/// deletes the note. `expected_text` is the text the user saw, or absent
/// when they saw no note; the server rejects the write when the stored text
/// differs.
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
#[serde(deny_unknown_fields)]
pub struct SaveDailyNoteRequest {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub expected_text: Option<String>,
    pub text: String,
    #[serde(with = "timestamp::serde_text")]
    pub occurred_at: Timestamp,
    #[serde(flatten)]
    pub guard: WriteGuard,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
#[serde(
    tag = "kind",
    content = "value",
    rename_all = "snake_case",
    deny_unknown_fields
)]
pub enum MutationResultDto {
    Task(TaskDto),
    Project(ProjectDto),
    ArchivedInactive {
        count: usize,
    },
    Worklog(WorklogDto),
    WorklogSplit {
        earlier: WorklogDto,
        later: WorklogDto,
    },
    TrackingAlreadyActive(WorklogDto),
    TrackingSwitched {
        stopped: WorklogDto,
        started: WorklogDto,
    },
    TrackingAlreadyIdle,
    /// The note as stored after a save. `text` is absent after a delete.
    DailyNote {
        task_id: String,
        date: String,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        text: Option<String>,
    },
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
#[serde(deny_unknown_fields)]
pub struct MutationDto {
    pub request_id: String,
    pub replayed: bool,
    pub result: MutationResultDto,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
#[serde(deny_unknown_fields)]
pub struct WorklogCursorDto {
    pub id: String,
    pub revision: i64,
}

impl From<WorklogCursor> for WorklogCursorDto {
    fn from(cursor: WorklogCursor) -> Self {
        Self {
            id: cursor.id.to_string(),
            revision: cursor.revision,
        }
    }
}

impl From<GlobalWorklogCursor> for WorklogCursorDto {
    fn from(cursor: GlobalWorklogCursor) -> Self {
        Self {
            id: cursor.id.to_string(),
            revision: cursor.revision,
        }
    }
}

/// Reason a worklog cursor position from the wire is invalid.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum WorklogCursorError {
    InvalidId,
    NegativeRevision,
}

impl std::fmt::Display for WorklogCursorError {
    fn fmt(&self, formatter: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        formatter.write_str(match self {
            Self::InvalidId => "invalid worklog id",
            Self::NegativeRevision => "cursor revision must be nonnegative",
        })
    }
}

impl std::error::Error for WorklogCursorError {}

/// Validates a worklog cursor position and returns its ID and revision.
///
/// The revision is checked before the ID. Callers build their task or global
/// cursor type from the returned pair.
pub fn parse_worklog_cursor(
    id: &str,
    revision: i64,
) -> Result<(WorklogId, i64), WorklogCursorError> {
    if revision < 0 {
        return Err(WorklogCursorError::NegativeRevision);
    }
    let id = id.parse().map_err(|_| WorklogCursorError::InvalidId)?;
    Ok((id, revision))
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
#[serde(deny_unknown_fields)]
pub struct WorklogPageDto {
    pub worklogs: Vec<WorklogDto>,
    pub next_cursor: Option<WorklogCursorDto>,
}

impl WorklogPageDto {
    pub fn from_page(page: &WorklogPage) -> Self {
        Self::from_parts(&page.worklogs, page.next_cursor.map(Into::into))
    }

    pub fn from_global_page(page: &GlobalWorklogPage) -> Self {
        Self::from_parts(&page.worklogs, page.next_cursor.map(Into::into))
    }

    fn from_parts(worklogs: &[Worklog], next_cursor: Option<WorklogCursorDto>) -> Self {
        Self {
            worklogs: worklogs.iter().map(WorklogDto::from).collect(),
            next_cursor,
        }
    }
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
#[serde(deny_unknown_fields)]
pub struct ReportRowDto {
    pub task_id: String,
    pub duration_us: i64,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
#[serde(deny_unknown_fields)]
pub struct ReportDto {
    #[serde(with = "timestamp::serde_text")]
    pub start: Timestamp,
    #[serde(with = "timestamp::serde_text")]
    pub end: Timestamp,
    #[serde(with = "timestamp::serde_text")]
    pub now: Timestamp,
    pub rows: Vec<ReportRowDto>,
    pub total_us: i64,
}

impl ReportDto {
    pub fn from_totals(
        totals: &ReportTotals,
        start: Timestamp,
        end: Timestamp,
        now: Timestamp,
    ) -> Self {
        Self {
            start,
            end,
            now,
            rows: totals
                .rows
                .iter()
                .map(|row| ReportRowDto {
                    task_id: row.task.id().to_string(),
                    duration_us: i64::try_from(row.duration.as_micros())
                        .expect("report duration validated by application"),
                })
                .collect(),
            total_us: i64::try_from(totals.total.as_micros())
                .expect("report duration validated by application"),
        }
    }
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "snake_case")]
pub enum ErrorCode {
    InvalidRequest,
    NotFound,
    Conflict,
    WorklogChanged,
    WorklogHistoryChanged,
    WorklogOverlap,
    ActiveWorklog,
    ActiveTask,
    InactiveTaskCandidatesChanged,
    DailyNoteChanged,
    Internal,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
#[serde(deny_unknown_fields)]
pub struct ErrorDto {
    pub code: ErrorCode,
    pub message: String,
}

#[cfg(test)]
mod tests {
    use super::*;

    const ID: &str = "00000000-0000-7000-8000-000000000001";

    #[test]
    fn task_list_items_keep_their_latest_work_start() {
        let at = Timestamp::from_second(100).unwrap();
        let task = Task::create(
            tracker_domain::TaskId::generate(),
            tracker_domain::TaskName::new("Review").unwrap(),
            at,
        );
        let item = TaskListItem {
            task: task.clone(),
            latest_work_start: Some(at),
        };
        assert_eq!(TaskDto::from(&item).latest_work_start, Some(at));
        assert_eq!(TaskDto::from(&task).latest_work_start, None);
    }

    #[test]
    fn a_worklog_range_lists_each_task_once_by_id() {
        let at = |seconds| Timestamp::from_second(seconds).unwrap();
        let task = |tag: u128, name: &str| {
            Task::create(
                format!("00000000-0000-7000-8000-{tag:012}")
                    .parse()
                    .unwrap(),
                tracker_domain::TaskName::new(name).unwrap(),
                at(100),
            )
        };
        let row = |tag: u128, task: &Task, start, end: Option<i64>| TaskWorklog {
            task: task.clone(),
            worklog: Worklog::new(
                format!("00000000-0000-7000-8000-{tag:012}")
                    .parse()
                    .unwrap(),
                task.id(),
                at(start),
                end.map(at),
            )
            .unwrap(),
        };
        let (alpha, beta) = (task(1, "alpha"), task(2, "beta"));
        let rows = [
            row(1, &beta, 200, Some(300)),
            row(2, &alpha, 250, Some(260)),
            row(3, &beta, 400, None),
        ];
        let dto = WorklogRangeDto::from_rows(at(150), at(500), &rows, &[]);
        assert_eq!(
            serde_json::to_value(&dto).unwrap(),
            serde_json::json!({
                "from": "1970-01-01T00:02:30Z",
                "to": "1970-01-01T00:08:20Z",
                "tasks": [TaskDto::from(&alpha), TaskDto::from(&beta)],
                "worklogs": rows.iter().map(|row| WorklogDto::from(&row.worklog)).collect::<Vec<_>>(),
                "projects": [],
            })
        );
    }

    #[test]
    fn tasks_projects_and_project_writes_use_the_documented_wire_form() {
        let at = Timestamp::from_second(100).unwrap();
        let project = Project::create(
            ID.parse().unwrap(),
            tracker_domain::ProjectName::new("Globex").unwrap(),
            at,
        );
        let name = tracker_domain::TaskName::new("Review").unwrap();
        let task = Task::create_in_project(
            tracker_domain::TaskId::generate(),
            name.clone(),
            Some(project.id()),
            at,
        );
        let without = Task::create(tracker_domain::TaskId::generate(), name, at);
        assert_eq!(TaskDto::from(&task).project_id.as_deref(), Some(ID));
        assert_eq!(
            serde_json::to_value(TaskDto::from(&without)).unwrap()["project_id"],
            serde_json::Value::Null
        );
        assert_eq!(
            serde_json::to_value(ProjectDto::from(&project)).unwrap(),
            serde_json::json!({
                "id": ID, "name": "Globex", "archived": false,
                "created_at": "1970-01-01T00:01:40Z", "updated_at": "1970-01-01T00:01:40Z",
            })
        );
        let request_id = serde_json::json!({ "request_id": ID });
        let moved: TaskChangeRequest = serde_json::from_value(serde_json::json!({
            "action": "move_to_project", "expected_project_id": null, "project_id": ID,
            "occurred_at": "1970-01-01T00:01:40Z", "request_id": ID,
        }))
        .unwrap();
        assert!(matches!(
            &moved,
            TaskChangeRequest::MoveToProject { expected_project_id: None, project_id: Some(id), .. }
                if id == ID
        ));
        assert_eq!(serde_json::to_value(moved.guard()).unwrap(), request_id);
        let renamed: ProjectChangeRequest = serde_json::from_value(serde_json::json!({
            "action": "rename", "expected_name": "Globex", "name": "Initech",
            "occurred_at": "1970-01-01T00:01:40Z", "request_id": ID,
        }))
        .unwrap();
        assert_eq!(serde_json::to_value(renamed.guard()).unwrap(), request_id);
        let created = CreateTaskRequest {
            task_id: ID.to_owned(),
            name: "Review".to_owned(),
            project_id: None,
            occurred_at: at,
            guard: WriteGuard {
                request_id: ID.to_owned(),
            },
        };
        assert!(
            !serde_json::to_value(&created)
                .unwrap()
                .as_object()
                .unwrap()
                .contains_key("project_id")
        );
    }

    #[test]
    fn task_change_requests_send_expected_name_only_when_present() {
        let archive = |expected_name: Option<&str>| TaskChangeRequest::Archive {
            expected_name: expected_name.map(str::to_owned),
            occurred_at: instant(100, 0),
            guard: WriteGuard {
                request_id: ID.to_owned(),
            },
        };
        assert_eq!(
            serde_json::to_value(archive(None)).unwrap(),
            serde_json::json!({
                "action": "archive", "occurred_at": "1970-01-01T00:01:40Z", "request_id": ID,
            })
        );
        assert_eq!(
            serde_json::to_value(archive(Some("Reviewed task"))).unwrap(),
            serde_json::json!({
                "action": "archive", "expected_name": "Reviewed task",
                "occurred_at": "1970-01-01T00:01:40Z", "request_id": ID,
            })
        );
        let renamed: TaskChangeRequest = serde_json::from_value(serde_json::json!({
            "action": "rename", "name": "Renamed task",
            "occurred_at": "1970-01-01T00:01:40Z", "request_id": ID,
        }))
        .unwrap();
        assert!(matches!(
            renamed,
            TaskChangeRequest::Rename {
                expected_name: None,
                name,
                ..
            } if name == "Renamed task"
        ));
    }

    #[test]
    fn daily_notes_and_saves_use_the_documented_wire_form() {
        let task_id = tracker_domain::TaskId::generate();
        let note = DailyNote::new(
            task_id,
            "2026-12-02".parse().unwrap(),
            tracker_domain::DailyNoteText::new("Reviewed").unwrap(),
        );
        assert_eq!(
            serde_json::to_value(DailyNoteDto::from(&note)).unwrap(),
            serde_json::json!({ "task_id": task_id.to_string(), "text": "Reviewed" })
        );
        let request: SaveDailyNoteRequest = serde_json::from_value(serde_json::json!({
            "text": "",
            "occurred_at": "2026-12-02T10:00:00Z",
            "request_id": ID,
        }))
        .unwrap();
        assert_eq!(request.expected_text, None);
        assert!(
            !serde_json::to_value(&request)
                .unwrap()
                .as_object()
                .unwrap()
                .contains_key("expected_text")
        );
        assert_eq!(
            serde_json::to_value(MutationResultDto::DailyNote {
                task_id: ID.to_owned(),
                date: "2026-12-02".to_owned(),
                text: None,
            })
            .unwrap(),
            serde_json::json!({
                "kind": "daily_note",
                "value": { "task_id": ID, "date": "2026-12-02" }
            })
        );
        assert_eq!(
            serde_json::to_value(ErrorCode::DailyNoteChanged).unwrap(),
            serde_json::json!("daily_note_changed")
        );
    }

    /// The instant `seconds` and `nanos` after the epoch, with `nanos` counted forward
    /// from the start of the second, also before the epoch.
    fn instant(seconds: i64, nanos: i32) -> Timestamp {
        Timestamp::new(seconds, nanos).unwrap()
    }

    fn worklog_json(start: &str, end: Option<&str>) -> serde_json::Value {
        serde_json::json!({ "id": ID, "task_id": ID, "start": start, "end": end })
    }

    /// Old and new clients and servers read each other's timestamps, so the
    /// text stays byte for byte the same: RFC 3339 in UTC with `Z`, no
    /// fraction for whole seconds, otherwise three, six or nine digits, and
    /// a four-digit year with a sign before year 0.
    #[test]
    fn timestamps_keep_their_wire_text() {
        for (seconds, nanos, text) in [
            (100, 0, "1970-01-01T00:01:40Z"),
            (100, 100_000_000, "1970-01-01T00:01:40.100Z"),
            (100, 120_000, "1970-01-01T00:01:40.000120Z"),
            (100, 123_456_000, "1970-01-01T00:01:40.123456Z"),
            (100, 123_456_789, "1970-01-01T00:01:40.123456789Z"),
            (100, 1, "1970-01-01T00:01:40.000000001Z"),
            (-1, 999_999_000, "1969-12-31T23:59:59.999999Z"),
            (1_700_000_000, 0, "2023-11-14T22:13:20Z"),
            (-62_167_219_200, 0, "0000-01-01T00:00:00Z"),
            (-62_198_755_200, 0, "-0001-01-01T00:00:00Z"),
            (253_402_207_200, 999_999_000, "9999-12-30T22:00:00.999999Z"),
        ] {
            let at = instant(seconds, nanos);
            let worklog = WorklogDto {
                id: ID.to_owned(),
                task_id: ID.to_owned(),
                start: at,
                end: Some(at),
            };
            assert_eq!(
                serde_json::to_string(&worklog).unwrap(),
                format!(r#"{{"id":"{ID}","task_id":"{ID}","start":"{text}","end":"{text}"}}"#),
            );
            let read: WorklogDto = serde_json::from_value(worklog_json(text, Some(text))).unwrap();
            assert_eq!(read, worklog, "{text}");
        }
        let running = WorklogDto {
            id: ID.to_owned(),
            task_id: ID.to_owned(),
            start: instant(100, 0),
            end: None,
        };
        assert_eq!(
            serde_json::to_value(&running).unwrap(),
            worklog_json("1970-01-01T00:01:40Z", None)
        );
    }

    /// Writers other than this crate may send an offset or another
    /// separator; each form names the same instant.
    #[test]
    fn timestamps_accept_other_rfc3339_spellings() {
        let expected = instant(1_700_000_000, 0);
        for text in [
            "2023-11-14T22:13:20Z",
            "2023-11-14t22:13:20z",
            "2023-11-14 22:13:20Z",
            "2023-11-14T22:13:20+00:00",
            "2023-11-14T22:13:20-00:00",
            "2023-11-15T00:13:20+02:00",
            "2023-11-15T00:13:20+0200",
            "2023-11-14T17:13:20-05:00",
            "2023-11-14T22:13:20.000Z",
            "2023-11-14T22:13:20.000000000Z",
        ] {
            let read: WorklogDto = serde_json::from_value(worklog_json(text, None)).unwrap();
            assert_eq!(read.start, expected, "{text}");
        }
        for (text, nanos) in [
            ("2023-11-14T22:13:20.1Z", 100_000_000),
            ("2023-11-14T22:13:20.12345Z", 123_450_000),
            ("2023-11-14T22:13:20.1234567Z", 123_456_700),
        ] {
            let read: WorklogDto = serde_json::from_value(worklog_json(text, None)).unwrap();
            assert_eq!(read.start, instant(1_700_000_000, nanos), "{text}");
        }
        for text in [
            "",
            "now",
            "2023-11-14",
            "2023-11-14T22:13:20",
            "2023-11-14T22:13Z",
            "2023-11-14T24:00:00Z",
            "2023-11-31T22:13:20Z",
            "2023-11-14T22:13:20+02",
            "2023-11-14T22:13:20.Z",
            "2023-11-14T22:13:20Z[UTC]",
        ] {
            assert!(
                serde_json::from_value::<WorklogDto>(worklog_json(text, None)).is_err(),
                "{text}"
            );
        }
    }

    /// An optional timestamp may be left out, also next to flattened fields.
    #[test]
    fn optional_timestamps_may_be_absent() {
        let task: TaskDto = serde_json::from_value(serde_json::json!({
            "id": ID,
            "name": "Review",
            "archived": false,
            "created_at": "1970-01-01T00:01:40Z",
            "updated_at": "1970-01-01T00:01:40Z",
        }))
        .unwrap();
        assert_eq!(task.latest_work_start, None);
        let split: SplitWorklogRequest = serde_json::from_value(serde_json::json!({
            "expected_task_id": ID,
            "expected_start": "1970-01-01T00:01:40Z",
            "split_at": "1970-01-01T00:02:00Z",
            "later_worklog_id": ID,
            "occurred_at": "1970-01-01T00:03:00Z",
            "request_id": ID,
        }))
        .unwrap();
        assert_eq!(split.expected_end, None);
        let change: WorklogChangeRequest = serde_json::from_value(serde_json::json!({
            "action": "correct",
            "expected_start": "1970-01-01T00:01:40Z",
            "replacement_start": "1970-01-01T00:01:50Z",
            "occurred_at": "1970-01-01T00:03:00Z",
            "request_id": ID,
        }))
        .unwrap();
        assert!(matches!(
            change,
            WorklogChangeRequest::Correct {
                expected_end: None,
                replacement_end: None,
                ..
            }
        ));
    }

    #[test]
    fn worklog_cursors_accept_valid_ids_with_nonnegative_revisions() {
        for revision in [0, 7] {
            let (id, parsed) = parse_worklog_cursor(ID, revision).unwrap();
            assert_eq!(id.to_string(), ID);
            assert_eq!(parsed, revision);
        }
    }

    #[test]
    fn worklog_cursors_reject_negative_revisions_before_invalid_ids() {
        assert_eq!(
            parse_worklog_cursor(ID, -1),
            Err(WorklogCursorError::NegativeRevision)
        );
        assert_eq!(
            parse_worklog_cursor("invalid", -1),
            Err(WorklogCursorError::NegativeRevision)
        );
        assert_eq!(
            parse_worklog_cursor("invalid", 0),
            Err(WorklogCursorError::InvalidId)
        );
    }

    #[test]
    fn worklog_cursor_errors_describe_the_rejected_field() {
        assert_eq!(
            WorklogCursorError::InvalidId.to_string(),
            "invalid worklog id"
        );
        assert_eq!(
            WorklogCursorError::NegativeRevision.to_string(),
            "cursor revision must be nonnegative"
        );
    }
}
