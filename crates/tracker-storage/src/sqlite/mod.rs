//! SQLite repository implementation.

mod daily_notes;
mod mapping;
mod projects;
mod reports;
mod tasks;
mod tracking;
mod worklogs;

use std::path::Path;
use std::time::Duration;

use jiff::Timestamp;
use rusqlite::{Connection, OpenFlags};
use tracker_application::{
    GlobalWorklogCursor, GlobalWorklogPage, InactiveTaskArchive, InactiveTaskPreviewRead,
    ReportRead, RepositoryError, TaskListItem, TaskListReportRead, TaskWorklog, TrackerRepository,
    WorklogCorrection, WorklogCursor, WorklogDeletion, WorklogMove, WorklogPage, WorklogSplit,
};
use tracker_domain::{
    DailyNote, DailyNoteText, InactivityPeriod, NoteDate, Project, ProjectId, ProjectName, Task,
    TaskId, TaskName, Worklog, WorklogId, WorklogTimes,
};

use crate::{StorageError, error, migrate, paths};

pub(crate) use self::mapping::timestamp_to_us;

/// How long a connection waits for a database locked by another process
/// before giving up.
const BUSY_TIMEOUT: Duration = Duration::from_secs(5);

/// A tracker repository backed by a bundled SQLite database.
#[derive(Debug)]
pub struct SqliteRepository {
    conn: Connection,
}

impl SqliteRepository {
    /// Opens the database at the given path, creating the file and running
    /// pending migrations.
    ///
    /// A missing file is created with owner-only permissions. An existing
    /// file must be a regular file owned by the current user; a symbolic
    /// link is rejected, and permissions of an owned file are repaired to
    /// owner-only. The file itself is opened with `SQLITE_OPEN_NOFOLLOW`,
    /// so a link swapped in later cannot be followed. Parent directories
    /// must already exist; use [`crate::ensure_app_data_dir`] for the standard
    /// database location.
    pub fn open(path: impl AsRef<Path>) -> Result<Self, StorageError> {
        let path = paths::prepare_database_file(path.as_ref())?;
        let flags = OpenFlags::SQLITE_OPEN_READ_WRITE.union(OpenFlags::SQLITE_OPEN_NOFOLLOW);
        let conn = Connection::open_with_flags(&path, flags)?;
        Self::prepare(conn)
    }

    /// Opens a private in-memory database for tests.
    #[cfg(any(test, feature = "test-support"))]
    pub fn open_in_memory() -> Result<Self, StorageError> {
        let conn = Connection::open_in_memory()?;
        Self::prepare(conn)
    }

    fn prepare(conn: Connection) -> Result<Self, StorageError> {
        conn.busy_timeout(BUSY_TIMEOUT)?;
        conn.pragma_update(None, "foreign_keys", true)?;
        migrate::migrate(&conn)?;
        Ok(Self { conn })
    }

    /// Gives this crate's unit tests direct access to the SQLite connection.
    ///
    /// This is not part of the application repository ports.
    #[cfg(test)]
    pub fn connection(&self) -> &Connection {
        &self.conn
    }
}

impl TrackerRepository for SqliteRepository {
    fn load_task_item(&self, id: TaskId) -> Result<Option<TaskListItem>, RepositoryError> {
        tasks::task_item_by_id_on(&self.conn, id).map_err(Into::into)
    }

    fn load_task_catalog(&self) -> Result<Vec<TaskListItem>, RepositoryError> {
        self.list_task_items().map_err(Into::into)
    }

    fn create_task(&self, task: Task) -> Result<(), RepositoryError> {
        SqliteRepository::create_task(self, task).map_err(Into::into)
    }

    fn compare_and_move_task_to_project(
        &self,
        id: TaskId,
        expected_project_id: Option<ProjectId>,
        project_id: Option<ProjectId>,
        occurred_at: Timestamp,
    ) -> Result<Task, RepositoryError> {
        SqliteRepository::compare_and_move_task_to_project(
            self,
            id,
            expected_project_id,
            project_id,
            occurred_at,
        )
        .map_err(Into::into)
    }

    fn load_task_tracking_resources(
        &self,
    ) -> Result<(Vec<TaskListItem>, Option<Worklog>), RepositoryError> {
        SqliteRepository::load_task_tracking_resources(self).map_err(Into::into)
    }

    fn rename_task(
        &self,
        id: TaskId,
        name: TaskName,
        occurred_at: Timestamp,
    ) -> Result<Task, RepositoryError> {
        SqliteRepository::rename_task(self, id, name, occurred_at).map_err(Into::into)
    }

    fn archive_task(&self, id: TaskId, occurred_at: Timestamp) -> Result<Task, RepositoryError> {
        SqliteRepository::archive_task(self, id, occurred_at).map_err(Into::into)
    }

    /// Exposes SQLite's atomic reviewed-name rename through the backend-neutral repository port.
    fn compare_and_rename_task(
        &self,
        id: TaskId,
        expected_name: &TaskName,
        name: TaskName,
        occurred_at: Timestamp,
    ) -> Result<Task, RepositoryError> {
        SqliteRepository::compare_and_rename_task(self, id, expected_name, name, occurred_at)
            .map_err(Into::into)
    }

    /// Exposes SQLite's atomic reviewed-name archive through the backend-neutral repository port.
    fn compare_and_archive_task(
        &self,
        id: TaskId,
        expected_name: &TaskName,
        occurred_at: Timestamp,
    ) -> Result<Task, RepositoryError> {
        SqliteRepository::compare_and_archive_task(self, id, expected_name, occurred_at)
            .map_err(Into::into)
    }

    /// Returns the persisted restored task through the port, converting storage failures to repository errors.
    fn unarchive_task(&self, id: TaskId, occurred_at: Timestamp) -> Result<Task, RepositoryError> {
        SqliteRepository::unarchive_task(self, id, occurred_at).map_err(Into::into)
    }

    fn preview_inactive_tasks_with_period(
        &self,
        as_of: Timestamp,
        period: InactivityPeriod,
    ) -> Result<InactiveTaskPreviewRead, RepositoryError> {
        SqliteRepository::preview_inactive_tasks_with_period(self, as_of, period)
            .map_err(Into::into)
    }

    fn archive_inactive_tasks_with_period(
        &self,
        expected_ids: &[TaskId],
        as_of: Timestamp,
        period: InactivityPeriod,
    ) -> Result<InactiveTaskArchive, RepositoryError> {
        SqliteRepository::archive_inactive_tasks_with_period(self, expected_ids, as_of, period)
            .map_err(Into::into)
    }

    fn task_list_report_read(
        &self,
        start: Timestamp,
        end: Timestamp,
        now: Timestamp,
    ) -> Result<TaskListReportRead, RepositoryError> {
        SqliteRepository::task_list_report_read(self, start, end, now).map_err(Into::into)
    }

    fn report_read(
        &self,
        start: Timestamp,
        end: Timestamp,
        now: Timestamp,
    ) -> Result<ReportRead, RepositoryError> {
        SqliteRepository::report_read(self, start, end, now).map_err(Into::into)
    }

    fn active_worklog(&self) -> Result<Option<Worklog>, RepositoryError> {
        SqliteRepository::active_worklog(self).map_err(Into::into)
    }

    fn insert_worklog(&self, worklog: &Worklog) -> Result<(), RepositoryError> {
        SqliteRepository::insert_worklog(self, worklog).map_err(Into::into)
    }

    fn stop_worklog(
        &self,
        id: WorklogId,
        expected_start: Timestamp,
        end: Timestamp,
    ) -> Result<Worklog, RepositoryError> {
        SqliteRepository::stop_worklog(self, id, expected_start, end).map_err(Into::into)
    }

    fn switch_worklog(
        &self,
        id: WorklogId,
        expected_start: Timestamp,
        stop_at: Timestamp,
        next: &Worklog,
    ) -> Result<(), RepositoryError> {
        SqliteRepository::switch_worklog(self, id, expected_start, stop_at, next)
            .map_err(Into::into)
    }

    fn global_worklog_page(
        &self,
        after: Option<&GlobalWorklogCursor>,
    ) -> Result<GlobalWorklogPage, RepositoryError> {
        SqliteRepository::global_worklog_page(self, after).map_err(Into::into)
    }

    fn worklogs_in_range(
        &self,
        from: Timestamp,
        to: Timestamp,
    ) -> Result<Vec<TaskWorklog>, RepositoryError> {
        SqliteRepository::worklogs_in_range(self, from, to).map_err(Into::into)
    }

    fn find_worklog(&self, id: WorklogId) -> Result<Option<Worklog>, RepositoryError> {
        SqliteRepository::find_worklog(self, id).map_err(Into::into)
    }

    fn compare_and_move_worklog(
        &self,
        id: WorklogId,
        expected_source_task_id: TaskId,
        expected: WorklogTimes,
        destination_task_id: TaskId,
    ) -> Result<WorklogMove, RepositoryError> {
        SqliteRepository::compare_and_move_worklog(
            self,
            id,
            expected_source_task_id,
            expected,
            destination_task_id,
        )
        .map_err(Into::into)
    }

    fn compare_and_split_worklog(
        &self,
        expected_task_id: TaskId,
        expected: WorklogTimes,
        earlier: &Worklog,
        later: &Worklog,
    ) -> Result<WorklogSplit, RepositoryError> {
        SqliteRepository::compare_and_split_worklog(
            self,
            expected_task_id,
            expected,
            earlier,
            later,
        )
        .map_err(Into::into)
    }

    fn compare_and_set_worklog_times(
        &self,
        id: WorklogId,
        expected: WorklogTimes,
        replacement: WorklogTimes,
    ) -> Result<WorklogCorrection, RepositoryError> {
        SqliteRepository::compare_and_set_worklog_times(self, id, expected, replacement)
            .map_err(Into::into)
    }

    fn compare_and_delete_completed_worklog(
        &self,
        id: WorklogId,
        expected_task_id: TaskId,
        expected: WorklogTimes,
    ) -> Result<WorklogDeletion, RepositoryError> {
        SqliteRepository::compare_and_delete_completed_worklog(self, id, expected_task_id, expected)
            .map_err(Into::into)
    }

    fn worklog_page(
        &self,
        task_id: TaskId,
        after: Option<&WorklogCursor>,
    ) -> Result<WorklogPage, RepositoryError> {
        SqliteRepository::worklog_page(self, task_id, after).map_err(Into::into)
    }

    fn daily_notes(&self, date: NoteDate) -> Result<Vec<DailyNote>, RepositoryError> {
        SqliteRepository::daily_notes(self, date).map_err(Into::into)
    }

    fn compare_and_set_daily_note(
        &self,
        task_id: TaskId,
        date: NoteDate,
        expected: Option<&DailyNoteText>,
        text: Option<&DailyNoteText>,
        occurred_at: Timestamp,
    ) -> Result<Option<DailyNote>, RepositoryError> {
        SqliteRepository::compare_and_set_daily_note(
            self,
            task_id,
            date,
            expected,
            text,
            occurred_at,
        )
        .map_err(Into::into)
    }

    fn projects(&self) -> Result<Vec<Project>, RepositoryError> {
        SqliteRepository::projects(self).map_err(Into::into)
    }

    fn create_project(&self, project: &Project) -> Result<(), RepositoryError> {
        SqliteRepository::create_project(self, project).map_err(Into::into)
    }

    fn compare_and_rename_project(
        &self,
        id: ProjectId,
        expected_name: &ProjectName,
        name: ProjectName,
        occurred_at: Timestamp,
    ) -> Result<Project, RepositoryError> {
        SqliteRepository::compare_and_rename_project(self, id, expected_name, name, occurred_at)
            .map_err(Into::into)
    }
}

#[cfg(test)]
mod tests;

#[cfg(test)]
mod unit_tests {
    use super::mapping::{
        task_from_stored, task_id_from_stored, timestamp_to_us, us_to_timestamp,
        worklog_from_stored, worklog_id_from_stored,
    };
    use super::*;

    #[cfg(unix)]
    #[test]
    fn a_database_below_a_symlinked_ancestor_opens_through_a_physical_path() {
        let temp = tempfile::tempdir().unwrap();
        let real = temp.path().join("real");
        std::fs::create_dir(&real).unwrap();
        let link = temp.path().join("link");
        std::os::unix::fs::symlink(&real, &link).unwrap();

        let repository = SqliteRepository::open(link.join("tracker.db")).unwrap();

        assert!(repository.list_tasks().unwrap().is_empty());
        assert!(real.join("tracker.db").is_file());
    }

    #[test]
    fn timestamp_round_trips_through_microseconds() {
        let time = Timestamp::new(1_700_000_000, 123_456_000).unwrap();
        assert_eq!(us_to_timestamp(timestamp_to_us(time)).unwrap(), time);
    }

    /// Stored microseconds read back to the same instant and write back to
    /// the same number, before the epoch and in year 0 included.
    #[test]
    fn stored_microseconds_round_trip_exactly() {
        for us in [
            -62_198_755_200_000_000,
            -62_167_219_200_000_000,
            -1_000_001,
            -1,
            0,
            1,
            1_700_000_000_123_456,
            253_402_207_200_999_999,
        ] {
            assert_eq!(timestamp_to_us(us_to_timestamp(us).unwrap()), us, "{us}");
        }
        assert_eq!(
            us_to_timestamp(-1).unwrap(),
            Timestamp::new(-1, 999_999_000).unwrap()
        );
    }

    /// A count outside the instants jiff supports, years -9999 to 9999, is
    /// corrupt data. chrono read counts up to year 262142.
    #[test]
    fn stored_microseconds_outside_the_supported_instants_are_corrupt() {
        let first = Timestamp::MIN.as_microsecond();
        let last = Timestamp::MAX.as_microsecond();
        assert_eq!(us_to_timestamp(first).unwrap(), Timestamp::MIN);
        assert!(us_to_timestamp(last).is_ok());
        for us in [first - 1, last + 1, i64::MIN, i64::MAX] {
            assert!(matches!(
                us_to_timestamp(us),
                Err(StorageError::CorruptData("timestamp"))
            ));
        }
    }

    /// Digits below a microsecond are cut toward the earlier instant, also
    /// before the epoch.
    #[test]
    fn sub_microsecond_digits_round_toward_the_past() {
        for (seconds, nanos, us) in [
            (0, 999, 0),
            (0, 1_999, 1),
            (-1, 999_999_999, -1),
            (-1, 999_998_001, -2),
            (-1, 1, -1_000_000),
        ] {
            let at = Timestamp::new(seconds, nanos).unwrap();
            assert_eq!(timestamp_to_us(at), us, "{seconds} {nanos}");
        }
    }

    #[test]
    fn identifiers_round_trip_through_text() {
        let task_id = TaskId::generate();
        let restored = task_id_from_stored(&task_id.to_string()).unwrap();
        assert_eq!(restored, task_id);
        let worklog_id = WorklogId::generate();
        let restored = worklog_id_from_stored(&worklog_id.to_string()).unwrap();
        assert_eq!(restored, worklog_id);
        assert!(matches!(
            task_id_from_stored("not-a-uuid"),
            Err(StorageError::InvalidId(_))
        ));
    }

    #[test]
    fn stored_task_values_reject_control_and_oversized_names() {
        let error = task_from_stored(
            TaskId::generate().to_string(),
            "bad \u{1b} name".to_owned(),
            false,
            None,
            0,
            0,
        )
        .expect_err("control characters make a name corrupt");
        assert!(matches!(error, StorageError::CorruptData("task name")));

        let error = task_from_stored(
            TaskId::generate().to_string(),
            "a".repeat(TaskName::MAX_LEN + 1),
            false,
            None,
            0,
            0,
        )
        .expect_err("an oversized name is corrupt");
        assert!(matches!(error, StorageError::CorruptData("task name")));
    }

    #[test]
    fn stored_task_values_reject_an_invalid_project_id() {
        let error = task_from_stored(
            TaskId::generate().to_string(),
            "Code review".to_owned(),
            false,
            Some("not-a-uuid".to_owned()),
            0,
            0,
        )
        .expect_err("a project id must be a UUID");
        assert!(matches!(error, StorageError::InvalidId(_)));
    }

    #[test]
    fn stored_worklog_values_reject_a_zero_duration_interval() {
        let error = worklog_from_stored(
            WorklogId::generate().to_string(),
            TaskId::generate().to_string(),
            100,
            Some(100),
        )
        .expect_err("zero duration is corrupt");
        assert!(matches!(
            error,
            StorageError::CorruptData("worklog interval")
        ));
    }

    #[test]
    fn connections_wait_for_each_other_within_the_busy_timeout() {
        let temp = tempfile::tempdir().unwrap();
        let path = temp.path().join("tracker.db");
        let writer = SqliteRepository::open(&path).unwrap();
        writer
            .create_task(Task::create(
                TaskId::generate(),
                TaskName::new("held").unwrap(),
                Timestamp::from_second(100).unwrap(),
            ))
            .unwrap();
        // A second connection on the same file can read and write while the
        // first is open; SQLite serializes through the busy timeout.
        let reader = SqliteRepository::open(&path).unwrap();
        assert_eq!(reader.list_tasks().unwrap().len(), 1);
        reader
            .create_task(Task::create(
                TaskId::generate(),
                TaskName::new("next").unwrap(),
                Timestamp::from_second(100).unwrap(),
            ))
            .unwrap();
        assert_eq!(writer.list_tasks().unwrap().len(), 2);
    }
}
