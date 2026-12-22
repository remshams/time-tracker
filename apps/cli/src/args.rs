use std::path::PathBuf;

use clap::{Args, Parser, Subcommand, ValueEnum};
use jiff::Timestamp;
use jiff::civil::Date;
use jiff::tz::TimeZone;
use tracker_domain::{NoteDate, TaskId, WorklogId};

#[derive(Debug, Parser)]
#[command(
    name = "tt-cli",
    version,
    about = "Time Tracker commands for scripts and agents"
)]
pub struct Cli {
    /// Use an explicit SQLite database instead of the TUI's default database.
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
    List {
        #[arg(long, value_enum, default_value = "active")]
        state: TaskState,
        #[arg(long, value_enum, default_value = "worked")]
        sort: TaskSort,
        /// Case-insensitive subsequence search, ordered by recent activity.
        #[arg(long)]
        search: Option<String>,
    },
    Get {
        task_id: TaskId,
    },
    Create {
        name: String,
    },
    Rename {
        task_id: TaskId,
        name: String,
    },
    Archive {
        task_id: TaskId,
    },
    Restore {
        task_id: TaskId,
    },
    /// Preview tasks inactive for more than 14 days. Keep the returned token.
    PreviewInactive,
    /// Archive exactly the previously previewed candidate set.
    ArchiveInactive {
        /// JSON token from preview-inactive, or @PATH containing that token.
        #[arg(long)]
        preview: String,
        /// Explicit consent to archive the previewed tasks.
        #[arg(long, required = true)]
        yes: bool,
    },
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
    Status,
    /// Start or switch atomically. Starting the active task leaves it running.
    Start {
        task_id: TaskId,
    },
    /// Stop only the expected timer. Repeating a stop while idle is safe.
    Stop {
        #[arg(long)]
        expected_active: WorklogId,
    },
}

#[derive(Debug, Args)]
pub struct ExpectedTimes {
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
        #[arg(long)]
        task: Option<TaskId>,
        /// JSON next_cursor from the preceding page.
        #[arg(long)]
        cursor: Option<String>,
    },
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
    Move {
        worklog_id: WorklogId,
        destination_task: TaskId,
        #[arg(long)]
        expected_task: TaskId,
        #[command(flatten)]
        expected: ExpectedTimes,
    },
    Delete {
        worklog_id: WorklogId,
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
    #[arg(long, requires = "to", value_parser = date)]
    pub from: Option<Date>,
    /// Last inclusive calendar date, YYYY-MM-DD.
    #[arg(long, requires = "from", value_parser = date)]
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

/// Reads a calendar date such as `2026-10-05`. The messages are chrono's.
pub fn date(value: &str) -> Result<Date, String> {
    tracker_domain::calendar::parse_date(value).ok_or_else(|| {
        if value.is_empty() {
            "premature end of input"
        } else {
            "input contains invalid characters"
        }
        .to_owned()
    })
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
