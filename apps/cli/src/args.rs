use std::path::PathBuf;

use clap::{Args, Parser, Subcommand, ValueEnum};
use jiff::Timestamp;
use jiff::civil::Date;
use jiff::tz::TimeZone;
use tracker_domain::calendar::read_date;
use tracker_domain::{NoteDate, ProjectId, TaskId, WorklogId};

#[derive(Debug, Parser)]
#[command(
    name = "tt-cli",
    version,
    about = "Time Tracker commands for scripts and agents",
    after_help = "Error codes: invalid_input, operation_failed, storage, remote, worklog_not_found, worklog_changed, \
                  worklog_history_changed, worklog_overlap, active_worklog, active_task, inactive_candidates_changed, \
                  daily_note_changed, task_changed, project_changed. A server reports the last two as operation_failed."
)]
pub struct Cli {
    /// Use an explicit SQLite database instead of the TUI's default database. Its folder must exist.
    #[arg(long, global = true, conflicts_with = "server")]
    pub db: Option<PathBuf>,
    /// Use a tracker server, with no local database fallback.
    #[arg(long, global = true, conflicts_with = "db")]
    pub server: Option<String>,
    /// The operation timestamp. Defaults to the current instant.
    #[arg(long, global = true, value_parser = timestamp)]
    pub at: Option<Timestamp>,
    #[command(subcommand)]
    pub command: Command,
}

#[derive(Debug, Subcommand)]
pub enum Command {
    /// Manage active and archived tasks.
    Tasks {
        #[command(subcommand)]
        command: Tasks,
    },
    /// List, create and rename projects, which group tasks.
    Projects {
        #[command(subcommand)]
        command: Projects,
    },
    /// Inspect tracking or set the desired tracking state.
    Tracking {
        #[command(subcommand)]
        command: Tracking,
    },
    /// Read or change worklog history with explicit concurrency guards.
    Worklogs {
        #[command(subcommand)]
        command: Worklogs,
    },
    /// Sum time in a half-open UTC interval or inclusive local calendar dates.
    Reports(ReportArgs),
    /// Read or write what was worked on for a task on one local calendar day.
    Notes {
        #[command(subcommand)]
        command: Notes,
    },
}

#[derive(Debug, Args)]
pub struct NoteDay {
    /// Local calendar date, YYYY-MM-DD. Defaults to today in the timezone.
    #[arg(long)]
    pub date: Option<NoteDate>,
    /// IANA timezone that decides today. Defaults to valid TZ, the system timezone, then UTC.
    #[arg(long, value_parser = timezone)]
    pub timezone: Option<TimeZone>,
}

#[derive(Debug, Subcommand)]
pub enum Notes {
    /// List every note of the day, including notes of archived tasks.
    Get {
        #[command(flatten)]
        day: NoteDay,
    },
    /// Store the task's note for the day. Empty text deletes the note.
    Set {
        task_id: TaskId,
        /// The note text. It may start with `-`, such as a bullet list.
        #[arg(allow_hyphen_values = true)]
        text: String,
        #[command(flatten)]
        day: NoteDay,
        /// The note text you read before. Without it, the current note is read and used.
        #[arg(long, allow_hyphen_values = true)]
        expected: Option<String>,
    },
}

#[derive(Debug, Subcommand)]
pub enum Tasks {
    /// List tasks with their project_id.
    List {
        /// Which tasks to list.
        #[arg(long, value_enum, default_value = "active")]
        state: TaskState,
        /// Newest first by last work, last change or creation. A search ignores it.
        #[arg(long, value_enum, default_value = "worked")]
        sort: TaskSort,
        /// Case-insensitive subsequence search. Equal names come first, then recent activity.
        #[arg(long)]
        search: Option<String>,
        /// Only the tasks of this project, which can be archived.
        #[arg(long)]
        project: Option<ProjectId>,
    },
    /// Show one task.
    Get { task_id: TaskId },
    /// Create a task. Several tasks can have the same name.
    Create {
        name: String,
        /// Create the task in this project. Without it, the task has no project.
        #[arg(long)]
        project: Option<ProjectId>,
    },
    /// Rename a task.
    Rename { task_id: TaskId, name: String },
    /// Archive a task.
    Archive { task_id: TaskId },
    /// Make an archived task active again, with its worklogs.
    Restore { task_id: TaskId },
    /// Move a task, and with it all its time, to a project or out of its project.
    SetProject {
        task_id: TaskId,
        #[arg(required_unless_present = "none", conflicts_with = "none")]
        project_id: Option<ProjectId>,
        /// Leave the task without a project.
        #[arg(long)]
        none: bool,
    },
    /// Preview tasks inactive for more than 14 days. Keep the returned token.
    PreviewInactive,
    /// Archive the previewed tasks. A server archives those that qualify when the command runs.
    ArchiveInactive {
        /// JSON token from preview-inactive, or @PATH containing that token.
        #[arg(long)]
        preview: String,
        /// Explicit consent to archive the previewed tasks.
        #[arg(long, required = true)]
        yes: bool,
    },
}

#[derive(Debug, Subcommand)]
pub enum Projects {
    /// List every project, including archived ones.
    List,
    /// Create a project. Its name must be unique, ignoring case.
    Create { name: String },
    /// Rename a project. The new name must be unique, ignoring case.
    Rename { project_id: ProjectId, name: String },
}

#[derive(Debug, Clone, Copy, ValueEnum)]
pub enum TaskState {
    Active,
    Archived,
    All,
}

#[derive(Debug, Clone, Copy, ValueEnum)]
pub enum TaskSort {
    Worked,
    Updated,
    Created,
}

#[derive(Debug, Subcommand)]
pub enum Tracking {
    /// Show the running worklog and its elapsed seconds.
    Status,
    /// Start or switch atomically. Starting the active task leaves it running.
    Start { task_id: TaskId },
    /// Stop only the expected timer. Repeating a stop while idle is safe.
    Stop {
        /// The running worklog's ID from `status`. Another running worklog is a conflict.
        #[arg(long)]
        expected_active: WorklogId,
    },
}

#[derive(Debug, Args)]
pub struct ExpectedTimes {
    /// The start you read before. Another stored start is a conflict.
    #[arg(long, value_parser = timestamp)]
    pub expected_start: Timestamp,
    /// RFC3339 timestamp with offset, or 'running' for an active worklog.
    #[arg(long, value_parser = end_timestamp)]
    pub expected_end: EndTimestamp,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct EndTimestamp(pub Option<Timestamp>);

#[derive(Debug, Subcommand)]
pub enum Worklogs {
    /// Read one page of up to 50 rows, including archived tasks.
    List {
        /// Only the worklogs of this task.
        #[arg(long)]
        task: Option<TaskId>,
        /// JSON next_cursor from the preceding page.
        #[arg(long)]
        cursor: Option<String>,
    },
    /// Change the start or end. A running worklog keeps running.
    Correct {
        worklog_id: WorklogId,
        #[command(flatten)]
        expected: ExpectedTimes,
        /// Replacement start. Omission preserves the expected start.
        #[arg(long, value_parser = timestamp)]
        start: Option<Timestamp>,
        /// Replacement end. Omission preserves the expected end.
        #[arg(long, value_parser = end_timestamp)]
        end: Option<EndTimestamp>,
    },
    /// Move a worklog to another active task. Its times stay.
    Move {
        worklog_id: WorklogId,
        destination_task: TaskId,
        /// The task you read before. Another stored task is a conflict.
        #[arg(long)]
        expected_task: TaskId,
        #[command(flatten)]
        expected: ExpectedTimes,
    },
    /// Delete a completed worklog.
    Delete {
        worklog_id: WorklogId,
        /// The task you read before. Another stored task is a conflict.
        #[arg(long)]
        expected_task: TaskId,
        #[command(flatten)]
        expected: ExpectedTimes,
        /// Explicit consent to permanently delete this completed worklog.
        #[arg(long, required = true)]
        yes: bool,
    },
}

#[derive(Debug, Clone, Copy, ValueEnum)]
pub enum Preset {
    Today,
    Yesterday,
    Week,
    Month,
    Year,
}

#[derive(Debug, Args)]
pub struct ReportArgs {
    /// Defaults to today when no explicit range is supplied.
    #[arg(value_enum, conflicts_with_all = ["start", "from"])]
    pub preset: Option<Preset>,
    /// Inclusive RFC3339 instant, with an explicit offset.
    #[arg(long, value_parser = timestamp, requires = "end", conflicts_with = "from")]
    pub start: Option<Timestamp>,
    /// Exclusive RFC3339 instant, with an explicit offset.
    #[arg(long, value_parser = timestamp, requires = "start", conflicts_with = "to")]
    pub end: Option<Timestamp>,
    /// First inclusive calendar date, YYYY-MM-DD.
    #[arg(long, requires = "to", value_parser = read_date)]
    pub from: Option<Date>,
    /// Last inclusive calendar date, YYYY-MM-DD.
    #[arg(long, requires = "from", value_parser = read_date)]
    pub to: Option<Date>,
    /// IANA timezone. Defaults to valid TZ, the system timezone, then UTC.
    #[arg(long, value_parser = timezone)]
    pub timezone: Option<TimeZone>,
}

/// Reads an IANA time zone name in its exact letter case. The message is
/// chrono-tz's.
pub fn timezone(value: &str) -> Result<TimeZone, String> {
    tracker_domain::calendar::time_zone(value).ok_or_else(|| "failed to parse timezone".to_owned())
}

pub fn timestamp(value: &str) -> Result<Timestamp, String> {
    tracker_protocol::timestamp::parse_strict(value)
        .map_err(|_| "expected an RFC3339 timestamp with a UTC offset".to_owned())
}

pub fn end_timestamp(value: &str) -> Result<EndTimestamp, String> {
    if value == "running" {
        Ok(EndTimestamp(None))
    } else {
        timestamp(value).map(|at| EndTimestamp(Some(at)))
    }
}
