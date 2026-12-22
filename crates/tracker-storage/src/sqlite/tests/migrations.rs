// SQLite migrations integration tests.

use super::*;

#[test]
fn migrations_create_the_schema_triggers_and_are_idempotent() {
    let temp = tempfile::tempdir().unwrap();
    let path = temp.path().join("nested").join("tracker.db");
    std::fs::create_dir_all(path.parent().unwrap()).unwrap();

    {
        let repository = SqliteRepository::open(&path).unwrap();
        repository
            .create_task(stamped_task(1, "first", 100, 100))
            .unwrap();
    }
    // Reopening applies no migration again and keeps the data.
    let reopened = SqliteRepository::open(&path).unwrap();
    assert_eq!(user_version(&reopened), LATEST_VERSION);
    let tasks = reopened.list_tasks().unwrap();
    assert_eq!(tasks.len(), 1);
    assert_eq!(tasks[0].name().as_str(), "first");
    let objects: Vec<(String, String)> = reopened
        .connection()
        .prepare("SELECT name, type FROM sqlite_master WHERE name LIKE 'worklogs%' ORDER BY name")
        .unwrap()
        .query_map([], |row| Ok((row.get(0)?, row.get(1)?)))
        .unwrap()
        .filter_map(Result::ok)
        .collect();
    assert!(objects.contains(&("worklogs".to_owned(), "table".to_owned())));
    assert!(objects.contains(&("worklogs_task_start".to_owned(), "index".to_owned())));
    assert!(objects.contains(&("worklogs_global_start".to_owned(), "index".to_owned())));
    for trigger in [
        "worklogs_bump_global_revision_insert",
        "worklogs_bump_global_revision_update",
        "worklogs_bump_global_revision_delete",
    ] {
        assert!(objects.contains(&(trigger.to_owned(), "trigger".to_owned())));
    }
    assert!(objects.contains(&(
        "worklogs_reject_archived_task".to_owned(),
        "trigger".to_owned()
    )));
    assert!(objects.contains(&(
        "worklogs_reject_same_task_overlap_insert".to_owned(),
        "trigger".to_owned()
    )));
    assert!(objects.contains(&(
        "worklogs_reject_same_task_overlap_update".to_owned(),
        "trigger".to_owned()
    )));
    assert!(objects.contains(&(
        "worklogs_reject_active_delete".to_owned(),
        "trigger".to_owned()
    )));
    let active_delete_trigger: String = reopened
        .connection()
        .query_row(
            "SELECT sql FROM sqlite_master
             WHERE type = 'trigger' AND name = 'worklogs_reject_active_delete'",
            [],
            |row| row.get(0),
        )
        .unwrap();
    assert!(active_delete_trigger.contains("BEFORE DELETE ON worklogs"));
    assert!(active_delete_trigger.contains("OLD.end_us IS NULL"));
    let revision_trigger: String = reopened
        .connection()
        .query_row(
            "SELECT sql FROM sqlite_master
             WHERE type = 'trigger' AND name = 'worklogs_bump_history_order_revision'",
            [],
            |row| row.get(0),
        )
        .unwrap();
    assert!(revision_trigger.contains("AFTER UPDATE OF task_id, start_us"));
    assert!(revision_trigger.contains("id = OLD.task_id"));
    assert!(revision_trigger.contains("id = NEW.task_id"));
}

#[test]
fn version_5_database_gains_global_history_without_changing_worklogs() {
    let temp = tempfile::tempdir().unwrap();
    let path = temp.path().join("tracker.db");
    {
        let repository = SqliteRepository::open(&path).unwrap();
        repository.create_task(named_task(1, "existing")).unwrap();
        repository
            .connection()
            .execute(
                "INSERT INTO worklogs (id, task_id, start_us, end_us) VALUES (?1, ?2, ?3, ?3 + 1)",
                rusqlite::params![
                    worklog_id(1).to_string(),
                    task_id(1).to_string(),
                    at(200).as_microsecond()
                ],
            )
            .unwrap();
        revert_to_version_7(&repository);
        repository
            .connection()
            .execute_batch(
                "DROP TRIGGER worklogs_reject_nonpositive_duration_insert;
             DROP TRIGGER worklogs_reject_nonpositive_duration_update;
             DROP TRIGGER worklogs_bump_global_revision_insert;
             DROP TRIGGER worklogs_bump_global_revision_update;
             DROP TRIGGER worklogs_bump_global_revision_delete;
             DROP INDEX worklogs_global_start;
             DROP TABLE global_worklog_revision;
             PRAGMA user_version = 5;",
            )
            .unwrap();
    }
    let repository = SqliteRepository::open(&path).unwrap();
    assert_eq!(user_version(&repository), LATEST_VERSION);
    assert_eq!(
        repository.global_worklog_page(None).unwrap().worklogs[0].id(),
        worklog_id(1)
    );
    let revision: i64 = repository
        .connection()
        .query_row(
            "SELECT revision FROM global_worklog_revision WHERE id = 1",
            [],
            |row| row.get(0),
        )
        .unwrap();
    assert_eq!(revision, 0);
}

#[test]
fn a_version_1_database_migrates_to_the_latest_version_and_keeps_every_record() {
    let temp = tempfile::tempdir().unwrap();
    let path = temp.path().join("tracker.db");
    create_v1_database(&path);

    // The backfill timestamp is captured between these two readings.
    let before = Timestamp::now();
    let repository = SqliteRepository::open(&path).unwrap();
    let after = Timestamp::now();
    assert_eq!(user_version(&repository), LATEST_VERSION);
    let backfill = repository.list_tasks().unwrap()[0].created_at();

    // Every task id, name, and archive flag survived.
    let tasks = repository.list_tasks().unwrap();
    let names: Vec<(String, bool)> = tasks
        .iter()
        .map(|task| (task.name().to_string(), task.is_archived()))
        .collect();
    assert_eq!(
        names,
        [
            ("Write release notes".to_owned(), false),
            ("Fix the coffee machine".to_owned(), true),
            ("Plan Friday's demo".to_owned(), false),
        ]
    );
    assert_eq!(tasks[0].id(), task_id(1));
    assert_eq!(tasks[1].id(), task_id(2));
    assert_eq!(tasks[2].id(), task_id(3));

    // Every v1 task is backfilled with one timestamp captured at migration
    // time: the same value on every row, created_at equal to updated_at,
    // inside the window this open observed.
    for task in &tasks {
        assert_eq!(task.created_at(), task.updated_at());
        assert_eq!(task.created_at(), backfill, "every migrated row shares it");
    }
    assert!(backfill >= before && backfill <= after, "got {backfill}");

    // Every worklog survived, including the active one.
    let worklogs = repository.list_worklogs(task_id(1)).unwrap();
    assert_eq!(worklogs.len(), 2);
    assert_eq!(worklogs[0].id(), worklog_id(11));
    assert_eq!(worklogs[0].start(), at(50));
    assert_eq!(worklogs[0].end(), Some(at(75)));
    assert_eq!(worklogs[1].id(), worklog_id(10));
    assert_eq!(worklogs[1].start(), at(100));
    assert_eq!(worklogs[1].end(), None);
    assert_eq!(
        repository.active_worklog().unwrap().unwrap().id(),
        worklog_id(10)
    );

    // The read model derives the latest work start from the migrated rows.
    let items = repository.list_task_items().unwrap();
    assert_eq!(items.len(), 3);
    assert_eq!(items[0].latest_work_start, Some(at(100)));
    assert_eq!(items[1].latest_work_start, None);
    assert_eq!(items[2].latest_work_start, None);

    // The rebuilt schema enforces its invariants again: a second active
    // worklog is rejected, and so is archiving the task that runs one.
    let second = Worklog::begin(worklog_id(42), task_id(3), at(300));
    assert!(matches!(
        repository.insert_worklog(&second),
        Err(StorageError::ActiveWorklogExists)
    ));
    assert!(matches!(
        repository.archive_task(task_id(1), at(300)),
        Err(StorageError::TaskIsActive { id }) if id == task_id(1)
    ));
}

#[test]
fn version_2_migration_preserves_identity_and_timestamp_values_exactly() {
    let temp = tempfile::tempdir().unwrap();
    let path = temp.path().join("tracker.db");
    let intervals = [(10, 1_000_001, Some(1_000_007)), (11, 1_000_007, None)];
    create_v2_database(&path, &intervals);

    let repository = SqliteRepository::open(&path).unwrap();

    assert_eq!(user_version(&repository), LATEST_VERSION);
    let task_values: (String, i64, i64) = repository
        .connection()
        .query_row(
            "SELECT id, created_at_us, updated_at_us FROM tasks WHERE id = ?1",
            [task_id(1).to_string()],
            |row| Ok((row.get(0)?, row.get(1)?, row.get(2)?)),
        )
        .unwrap();
    assert_eq!(task_values, (task_id(1).to_string(), 1_234_567, 2_345_678));
    let worklog_values: Vec<(String, String, i64, Option<i64>)> = repository
        .connection()
        .prepare("SELECT id, task_id, start_us, end_us FROM worklogs ORDER BY id")
        .unwrap()
        .query_map([], |row| {
            Ok((row.get(0)?, row.get(1)?, row.get(2)?, row.get(3)?))
        })
        .unwrap()
        .collect::<Result<_, _>>()
        .unwrap();
    assert_eq!(
        worklog_values,
        vec![
            (
                worklog_id(10).to_string(),
                task_id(1).to_string(),
                1_000_001,
                Some(1_000_007)
            ),
            (
                worklog_id(11).to_string(),
                task_id(1).to_string(),
                1_000_007,
                None
            ),
        ]
    );
}

#[test]
fn version_2_migration_rejects_overlap_and_rolls_back_every_schema_change() {
    let temp = tempfile::tempdir().unwrap();
    let path = temp.path().join("tracker.db");
    create_v2_database(&path, &[(10, 100, Some(200)), (11, 150, Some(250))]);

    let error = SqliteRepository::open(&path).expect_err("overlapping v2 rows must fail migration");
    assert!(matches!(
        error,
        StorageError::CorruptData("same-task worklog overlap")
    ));

    let connection = rusqlite::Connection::open(&path).unwrap();
    let version: i64 = connection
        .query_row("PRAGMA user_version", [], |row| row.get(0))
        .unwrap();
    assert_eq!(version, 2);
    let rows: Vec<(String, i64, Option<i64>)> = connection
        .prepare("SELECT id, start_us, end_us FROM worklogs ORDER BY id")
        .unwrap()
        .query_map([], |row| Ok((row.get(0)?, row.get(1)?, row.get(2)?)))
        .unwrap()
        .collect::<Result<_, _>>()
        .unwrap();
    assert_eq!(
        rows,
        vec![
            (worklog_id(10).to_string(), 100, Some(200)),
            (worklog_id(11).to_string(), 150, Some(250)),
        ]
    );
    let overlap_triggers: i64 = connection
        .query_row(
            "SELECT COUNT(*) FROM sqlite_master
             WHERE type = 'trigger' AND name LIKE 'worklogs_reject_same_task_overlap_%'",
            [],
            |row| row.get(0),
        )
        .unwrap();
    assert_eq!(overlap_triggers, 0);
}

#[test]
fn a_migration_is_not_applied_twice() {
    let temp = tempfile::tempdir().unwrap();
    let path = temp.path().join("tracker.db");
    create_v1_database(&path);
    let first = SqliteRepository::open(&path).unwrap();
    let task = first
        .find_task(task_id(1))
        .unwrap()
        .expect("the migrated task is stored");
    drop(first);

    let second = SqliteRepository::open(&path).unwrap();
    assert_eq!(user_version(&second), LATEST_VERSION);
    assert_eq!(second.find_task(task_id(1)).unwrap(), Some(task));
}

#[test]
fn strict_tables_reject_null_ids_and_non_integer_timestamps() {
    let repository = repo();
    let conn = repository.connection();
    assert!(
        conn.execute(
            "INSERT INTO tasks (id, name, archived) VALUES (NULL, 'name', 0)",
            []
        )
        .is_err()
    );
    // The timestamp columns are strict integers and cannot be missing.
    assert!(
        conn.execute(
            "INSERT INTO tasks (id, name, archived) VALUES
             ('00000000-0000-7000-8000-000000000001', 'name', 0)",
            [],
        )
        .is_err(),
        "the NOT NULL timestamp columns must reject a timestamp-less insert"
    );
    assert!(
        conn.execute(
            "INSERT INTO tasks (id, name, archived, created_at_us, updated_at_us) VALUES
             ('00000000-0000-7000-8000-000000000001', 'name', 0, 'not an integer', 0)",
            [],
        )
        .is_err()
    );
    // updated_at can never precede created_at.
    assert!(
        conn.execute(
            "INSERT INTO tasks (id, name, archived, created_at_us, updated_at_us) VALUES
             ('00000000-0000-7000-8000-000000000001', 'name', 0, 200, 199)",
            [],
        )
        .is_err(),
        "the updated >= created CHECK must reject a backwards pair"
    );
    conn.execute(
        "INSERT INTO tasks (id, name, archived, created_at_us, updated_at_us) VALUES
         ('00000000-0000-7000-8000-000000000001', 'name', 0, 0, 0)",
        [],
    )
    .unwrap();
    assert!(
        conn.execute(
            "INSERT INTO worklogs (id, task_id, start_us, end_us)
             VALUES (NULL, '00000000-0000-7000-8000-000000000001', 1, NULL)",
            [],
        )
        .is_err()
    );
    assert!(
        conn.execute(
            "INSERT INTO worklogs (id, task_id, start_us, end_us)
             VALUES ('00000000-0000-7000-8000-000000000002',
                     '00000000-0000-7000-8000-000000000001', 'not an integer', NULL)",
            [],
        )
        .is_err()
    );
}

#[test]
fn a_database_from_a_newer_version_is_rejected_without_changes() {
    let temp = tempfile::tempdir().unwrap();
    let path = temp.path().join("tracker.db");
    SqliteRepository::open(&path).unwrap();
    {
        let repository = SqliteRepository::open(&path).unwrap();
        repository
            .connection()
            .pragma_update(None, "user_version", 99)
            .unwrap();
    }
    let error = SqliteRepository::open(&path).expect_err("a future schema must be rejected");
    match error {
        StorageError::DatabaseTooNew { found, latest } => {
            assert_eq!(found, 99);
            assert_eq!(latest, LATEST_VERSION);
            assert!(error.to_string().contains("newer"));
        }
        other => panic!("expected DatabaseTooNew, got {other:?}"),
    }
    // The file is untouched: the version is still the future one.
    let raw = rusqlite::Connection::open(&path).unwrap();
    let version: i64 = raw
        .query_row("PRAGMA user_version", [], |row| row.get(0))
        .unwrap();
    assert_eq!(version, 99);
}

#[test]
fn a_version_4_database_gains_the_active_delete_guard() {
    let temp = tempfile::tempdir().unwrap();
    let path = temp.path().join("tracker.db");
    let task = named_task(1, "migrated");
    let completed = Worklog::new(worklog_id(1), task.id(), at(50), Some(at(75))).unwrap();
    let active = Worklog::begin(worklog_id(2), task.id(), at(100));
    {
        let repository = SqliteRepository::open(&path).unwrap();
        repository.create_task(task.clone()).unwrap();
        repository.insert_worklog(&completed).unwrap();
        repository.insert_worklog(&active).unwrap();
        revert_to_version_7(&repository);
        repository
            .connection()
            .execute_batch(
                "DROP TRIGGER worklogs_reject_nonpositive_duration_insert;
                 DROP TRIGGER worklogs_reject_nonpositive_duration_update;
                 DROP TRIGGER worklogs_reject_active_delete;
                 DROP TRIGGER worklogs_bump_global_revision_insert;
                 DROP TRIGGER worklogs_bump_global_revision_update;
                 DROP TRIGGER worklogs_bump_global_revision_delete;
                 DROP INDEX worklogs_global_start;
                 DROP TABLE global_worklog_revision;
                 PRAGMA user_version = 4;",
            )
            .unwrap();
    }

    let migrated = SqliteRepository::open(&path).unwrap();
    assert_eq!(user_version(&migrated), LATEST_VERSION);
    assert!(
        migrated
            .connection()
            .execute(
                "DELETE FROM worklogs WHERE id = ?1",
                [active.id().to_string()],
            )
            .is_err()
    );
    migrated
        .connection()
        .execute(
            "DELETE FROM worklogs WHERE id = ?1",
            [completed.id().to_string()],
        )
        .unwrap();
    assert_eq!(migrated.find_worklog(active.id()).unwrap(), Some(active));
}

#[test]
fn overlap_migration_uses_an_ordered_indexed_sweep_for_large_valid_history() {
    let temp = tempfile::tempdir().unwrap();
    let path = temp.path().join("tracker.db");
    let rows: Vec<_> = (1..=2_000)
        .map(|tag| (tag, i64::from(tag) * 10, Some(i64::from(tag) * 10 + 1)))
        .collect();
    create_v2_database(&path, &rows);

    let repository = SqliteRepository::open(&path).unwrap();
    assert_eq!(user_version(&repository), LATEST_VERSION);
    let plan: Vec<String> = repository
        .connection()
        .prepare("EXPLAIN QUERY PLAN SELECT id FROM worklogs WHERE task_id = ?1 ORDER BY start_us DESC, id")
        .unwrap()
        .query_map([task_id(1).to_string()], |row| row.get(3))
        .unwrap()
        .collect::<Result<_, _>>()
        .unwrap();
    assert!(
        plan.iter()
            .any(|detail| detail.contains("worklogs_task_start"))
    );
}

#[test]
fn version_3_database_gets_indexed_overlap_and_active_delete_guards() {
    let temp = tempfile::tempdir().unwrap();
    let path = temp.path().join("tracker.db");
    create_v2_database(&path, &[(1, 100, None)]);
    let connection = rusqlite::Connection::open(&path).unwrap();
    connection
        .execute(
            "INSERT INTO tasks (id, name, archived, created_at_us, updated_at_us)
             VALUES (?1, 'archived', 0, 100, 100)",
            [task_id(2).to_string()],
        )
        .unwrap();
    connection
        .execute(
            "INSERT INTO worklogs (id, task_id, start_us, end_us) VALUES (?1, ?2, 10, 20)",
            [worklog_id(2).to_string(), task_id(2).to_string()],
        )
        .unwrap();
    connection
        .execute(
            "UPDATE tasks SET archived = 1 WHERE id = ?1",
            [task_id(2).to_string()],
        )
        .unwrap();
    connection
        .execute(
            "INSERT INTO tasks (id, name, archived, created_at_us, updated_at_us)
             VALUES (?1, 'open', 0, 100, 100)",
            [task_id(3).to_string()],
        )
        .unwrap();
    connection
        .execute_batch(
            "ALTER TABLE tasks ADD COLUMN history_order_revision INTEGER NOT NULL DEFAULT 0;
             CREATE TRIGGER worklogs_reject_same_task_overlap_insert
             BEFORE INSERT ON worklogs BEGIN SELECT 1; END;
             CREATE TRIGGER worklogs_reject_same_task_overlap_update
             BEFORE UPDATE OF task_id, start_us, end_us ON worklogs BEGIN SELECT 1; END;
             CREATE TRIGGER worklogs_bump_history_order_revision
             AFTER UPDATE OF start_us ON worklogs BEGIN SELECT 1; END;",
        )
        .unwrap();
    connection.pragma_update(None, "user_version", 3).unwrap();
    drop(connection);

    let repository = SqliteRepository::open(&path).unwrap();
    assert_eq!(user_version(&repository), LATEST_VERSION);
    let active_id = worklog_id(1);
    let error = repository
        .connection()
        .execute(
            "UPDATE worklogs SET task_id = ?1 WHERE id = ?2",
            [task_id(2).to_string(), active_id.to_string()],
        )
        .expect_err("an active worklog cannot move to an archived task");
    assert!(matches!(
        error,
        rusqlite::Error::SqliteFailure(_, Some(message)) if message == "task is archived"
    ));

    // History imported before a task was archived remains editable.
    repository
        .connection()
        .execute(
            "UPDATE worklogs SET start_us = 11, end_us = 21 WHERE id = ?1",
            [worklog_id(2).to_string()],
        )
        .unwrap();

    repository
        .connection()
        .execute(
            "UPDATE worklogs SET task_id = ?1 WHERE id = ?2",
            [task_id(3).to_string(), worklog_id(2).to_string()],
        )
        .unwrap();
    assert_eq!(history_revision(&repository, task_id(2)), 2);
    assert_eq!(history_revision(&repository, task_id(3)), 1);
    repository
        .connection()
        .execute(
            "UPDATE worklogs SET start_us = 12 WHERE id = ?1",
            [worklog_id(2).to_string()],
        )
        .unwrap();
    assert_eq!(history_revision(&repository, task_id(2)), 2);
    assert_eq!(history_revision(&repository, task_id(3)), 2);
}

type DatabaseSnapshot = (i64, Vec<(String, Vec<Vec<rusqlite::types::Value>>)>);

fn database_snapshot(connection: &rusqlite::Connection) -> DatabaseSnapshot {
    let version = connection
        .query_row("PRAGMA user_version", [], |row| row.get(0))
        .unwrap();
    let tables = connection
        .prepare("SELECT name FROM sqlite_master WHERE type = 'table' ORDER BY name")
        .unwrap()
        .query_map([], |row| row.get::<_, String>(0))
        .unwrap()
        .collect::<Result<Vec<_>, _>>()
        .unwrap();
    let mut contents = Vec::new();
    for table in std::iter::once("sqlite_master".to_owned()).chain(tables) {
        let mut statement = connection
            .prepare(&format!(
                "SELECT * FROM \"{}\" ORDER BY rowid",
                table.replace('"', "\"\"")
            ))
            .unwrap();
        let count = statement.column_count();
        let rows = statement
            .query_map([], |row| {
                (0..count)
                    .map(|column| row.get(column))
                    .collect::<Result<Vec<rusqlite::types::Value>, _>>()
            })
            .unwrap()
            .collect::<Result<Vec<_>, _>>()
            .unwrap();
        contents.push((table, rows));
    }
    (version, contents)
}

#[test]
fn zero_duration_migration_deletes_only_zero_duration_rows_from_every_legacy_version() {
    for version in 1..=6 {
        let (_temp, path) = legacy_database_with_durations(version, &[(99, 42)]);
        let connection = rusqlite::Connection::open(&path).unwrap();
        let retained = worklog_rows(&connection)
            .into_iter()
            .filter(|row| row.0 != worklog_id(99).to_string())
            .collect::<Vec<_>>();
        assert_eq!(retained.len() + 1, worklog_rows(&connection).len());
        drop(connection);

        SqliteRepository::open(&path)
            .unwrap_or_else(|error| panic!("version {version} must migrate: {error}"));

        let connection = rusqlite::Connection::open(&path).unwrap();
        let migrated: i64 = connection
            .query_row("PRAGMA user_version", [], |row| row.get(0))
            .unwrap();
        assert_eq!(migrated, LATEST_VERSION, "version {version}");
        assert_eq!(worklog_rows(&connection), retained, "version {version}");
        let guards: i64 = connection
            .query_row(
                "SELECT COUNT(*) FROM sqlite_master WHERE type = 'trigger' AND name IN
                 ('worklogs_reject_nonpositive_duration_insert',
                  'worklogs_reject_nonpositive_duration_update')",
                [],
                |row| row.get(0),
            )
            .unwrap();
        assert_eq!(guards, 2, "version {version}");
    }
}

#[test]
fn negative_duration_migration_refuses_tampered_legacy_rows_without_data_or_schema_changes() {
    // Version 1 already rejects negative durations when rebuilding the worklogs table.
    for version in 2..=6 {
        let (_temp, path) = legacy_database_with_durations(version, &[(98, 42), (99, 41)]);
        let connection = rusqlite::Connection::open(&path).unwrap();
        let before = database_snapshot(&connection);
        drop(connection);
        let error = SqliteRepository::open(&path)
            .expect_err("negative-duration legacy data needs explicit repair");
        assert!(
            matches!(error, StorageError::NegativeDurationWorklogs),
            "version {version}: {error}"
        );
        let message = error.to_string();
        for guidance in [
            "end before they start",
            "Back up",
            "repair the invalid worklogs",
            "restore a backup",
            "No data or schema changes",
        ] {
            assert!(message.contains(guidance), "missing {guidance}: {message}");
        }
        let connection = rusqlite::Connection::open(&path).unwrap();
        assert_eq!(
            database_snapshot(&connection),
            before,
            "version {version} must roll back every change, including zero-duration deletion"
        );
    }
}

type WorklogRow = (String, String, i64, Option<i64>);

fn worklog_rows(connection: &rusqlite::Connection) -> Vec<WorklogRow> {
    connection
        .prepare("SELECT id, task_id, start_us, end_us FROM worklogs ORDER BY id")
        .unwrap()
        .query_map([], |row| {
            Ok((row.get(0)?, row.get(1)?, row.get(2)?, row.get(3)?))
        })
        .unwrap()
        .collect::<Result<Vec<_>, _>>()
        .unwrap()
}

/// Builds a database at a legacy schema version with extra completed rows
/// that start at 42 microseconds and end at each given `end_us`.
fn legacy_database_with_durations(
    version: i64,
    extra: &[(u32, i64)],
) -> (tempfile::TempDir, std::path::PathBuf) {
    let temp = tempfile::tempdir().unwrap();
    let path = temp.path().join("tracker.db");
    if version == 1 {
        create_v1_database(&path);
    } else if version == 2 {
        create_v2_database(&path, &[(10, 100, Some(200)), (11, 300, None)]);
    } else {
        let repository = SqliteRepository::open(&path).unwrap();
        repository.create_task(named_task(1, "retained")).unwrap();
        repository
            .insert_worklog(
                &Worklog::new(worklog_id(10), task_id(1), at(100), Some(at(200))).unwrap(),
            )
            .unwrap();
        repository
            .insert_worklog(&Worklog::begin(worklog_id(11), task_id(1), at(300)))
            .unwrap();
        revert_to_version_7(&repository);
        repository
            .connection()
            .execute_batch(
                "DROP TRIGGER worklogs_reject_nonpositive_duration_insert;
                DROP TRIGGER worklogs_reject_nonpositive_duration_update;",
            )
            .unwrap();
        if version < 6 {
            repository
                .connection()
                .execute_batch(
                    "DROP TRIGGER worklogs_bump_global_revision_insert;
                    DROP TRIGGER worklogs_bump_global_revision_update;
                    DROP TRIGGER worklogs_bump_global_revision_delete;
                    DROP INDEX worklogs_global_start;
                    DROP TABLE global_worklog_revision;",
                )
                .unwrap();
        }
        if version < 5 {
            repository
                .connection()
                .execute_batch("DROP TRIGGER worklogs_reject_active_delete;")
                .unwrap();
        }
        if version < 4 {
            repository
                .connection()
                .execute_batch(
                    "DROP TRIGGER worklogs_reject_archived_task_move;
                    DROP INDEX worklogs_nonzero_task_start;",
                )
                .unwrap();
        }
    }
    let connection = rusqlite::Connection::open(&path).unwrap();
    connection
        .pragma_update(None, "user_version", version)
        .unwrap();
    for &(tag, end_us) in extra {
        connection
            .pragma_update(None, "ignore_check_constraints", end_us < 42)
            .unwrap();
        connection
            .execute(
                "INSERT INTO worklogs (id, task_id, start_us, end_us) VALUES (?1, ?2, 42, ?3)",
                rusqlite::params![worklog_id(tag).to_string(), task_id(1).to_string(), end_us],
            )
            .unwrap();
    }
    connection
        .pragma_update(None, "ignore_check_constraints", false)
        .unwrap();
    (temp, path)
}

#[test]
fn positive_duration_guards_reject_sql_inserts_and_updates_without_revision_changes() {
    let repository = repo();
    repository.create_task(named_task(1, "guarded")).unwrap();
    let completed = Worklog::new(worklog_id(1), task_id(1), at(100), Some(at(200))).unwrap();
    let active = Worklog::begin(worklog_id(2), task_id(1), at(300));
    repository.insert_worklog(&completed).unwrap();
    repository.insert_worklog(&active).unwrap();
    let connection = repository.connection();
    let before = database_snapshot(connection);
    for sql in [
        "INSERT INTO worklogs (id, task_id, start_us, end_us) VALUES (?1, ?2, 42, 42)",
        "INSERT INTO worklogs (id, task_id, start_us, end_us) VALUES (?1, ?2, 42, 41)",
    ] {
        let error = connection
            .execute(sql, [worklog_id(99).to_string(), task_id(1).to_string()])
            .expect_err("nonpositive duration insert must fail");
        assert_eq!(
            crate::error::failure_message(&error),
            Some(crate::migrate::TRIGGER_WORKLOG_DURATION)
        );
        assert_eq!(database_snapshot(connection), before);
    }
    for sql in [
        "UPDATE worklogs SET end_us = start_us WHERE id = ?1",
        "UPDATE worklogs SET start_us = end_us WHERE id = ?1",
        "UPDATE worklogs SET end_us = start_us - 1 WHERE id = ?1",
    ] {
        assert!(
            connection
                .execute(sql, [completed.id().to_string()])
                .is_err()
        );
        assert_eq!(database_snapshot(connection), before);
    }
    assert!(
        connection
            .execute(
                "UPDATE worklogs SET end_us = start_us WHERE id = ?1",
                [active.id().to_string()]
            )
            .is_err()
    );
    assert_eq!(database_snapshot(connection), before);
}

/// Every row of the tables that exist at schema 8, as text per table.
fn rows_of_version_8_tables(connection: &rusqlite::Connection) -> Vec<Vec<String>> {
    [
        "SELECT concat_ws('|', id, name, archived, created_at_us, updated_at_us,
             history_order_revision) FROM tasks ORDER BY 1",
        "SELECT concat_ws('|', id, task_id, start_us, ifnull(end_us, 'running'))
             FROM worklogs ORDER BY 1",
        "SELECT concat_ws('|', task_id, note_date, text, updated_at_us)
             FROM daily_notes ORDER BY 1",
        "SELECT concat_ws('|', id, revision) FROM global_worklog_revision",
    ]
    .into_iter()
    .map(|sql| {
        connection
            .prepare(sql)
            .unwrap()
            .query_map([], |row| row.get(0))
            .unwrap()
            .collect::<Result<_, _>>()
            .unwrap()
    })
    .collect()
}

#[test]
fn a_version_8_database_gains_projects_and_keeps_every_row() {
    let temp = tempfile::tempdir().unwrap();
    let path = temp.path().join("tracker.db");
    let connection = rusqlite::Connection::open(&path).unwrap();
    crate::migrate::create_schema(&connection, 8);
    connection
        .execute_batch(&format!(
            "INSERT INTO tasks (id, name, archived, created_at_us, updated_at_us,
                 history_order_revision)
             VALUES ('{first}', 'Code review', 0, 100, 200, 3),
                    ('{second}', 'Code review', 0, 100, 100, 0);
             INSERT INTO worklogs (id, task_id, start_us, end_us)
             VALUES ('{done}', '{first}', 100, 200), ('{running}', '{second}', 300, NULL);
             UPDATE tasks SET archived = 1 WHERE id = '{first}';
             INSERT INTO daily_notes (task_id, note_date, text, updated_at_us)
             VALUES ('{first}', '2026-12-02', 'Reviewed', 400);",
            first = task_id(1),
            second = task_id(2),
            done = worklog_id(1),
            running = worklog_id(2),
        ))
        .unwrap();
    let before = rows_of_version_8_tables(&connection);
    assert_eq!(
        before.iter().map(Vec::len).collect::<Vec<_>>(),
        [2, 2, 1, 1]
    );
    drop(connection);

    let repository = SqliteRepository::open(&path).unwrap();

    assert_eq!(user_version(&repository), LATEST_VERSION);
    let connection = repository.connection();
    assert_eq!(rows_of_version_8_tables(connection), before);
    let assigned: i64 = connection
        .query_row("SELECT count(project_id) FROM tasks", [], |row| row.get(0))
        .unwrap();
    assert_eq!(assigned, 0, "existing tasks have no project");
    assert!(repository.projects().unwrap().is_empty());
    assert!(
        connection
            .execute("UPDATE tasks SET project_id = ?1", [task_id(9).to_string()])
            .is_err(),
        "a task can't reference a missing project"
    );
}
