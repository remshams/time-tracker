// Daily note persistence tests.

use tracker_domain::{DailyNote, DailyNoteText, NoteDate};

use super::*;

fn day(raw: &str) -> NoteDate {
    raw.parse().unwrap()
}

fn text(raw: &str) -> DailyNoteText {
    DailyNoteText::new(raw).unwrap()
}

fn stored_rows(repository: &SqliteRepository) -> Vec<(String, String, String, i64)> {
    repository
        .connection()
        .prepare("SELECT task_id, note_date, text, updated_at_us FROM daily_notes ORDER BY 1, 2")
        .unwrap()
        .query_map([], |row| {
            Ok((row.get(0)?, row.get(1)?, row.get(2)?, row.get(3)?))
        })
        .unwrap()
        .collect::<Result<_, _>>()
        .unwrap()
}

#[test]
fn notes_are_stored_per_task_and_day_and_read_back_in_task_order() {
    let repository = repo();
    let first = named_task(1, "first");
    let second = named_task(2, "second");
    repository.create_task(second.clone()).unwrap();
    repository.create_task(first.clone()).unwrap();
    let wednesday = day("2026-12-02");

    // Through the trait, as the application saves notes.
    let saved = TrackerRepository::compare_and_set_daily_note(
        &repository,
        second.id(),
        wednesday,
        None,
        Some(&text("Planned")),
        at(10),
    )
    .unwrap();
    repository
        .compare_and_set_daily_note(
            first.id(),
            wednesday,
            None,
            Some(&text("Line 1\nLine 2")),
            at(11),
        )
        .unwrap();
    repository
        .compare_and_set_daily_note(
            first.id(),
            day("2026-12-01"),
            None,
            Some(&text("Old")),
            at(12),
        )
        .unwrap();

    assert_eq!(
        saved,
        Some(DailyNote::new(second.id(), wednesday, text("Planned")))
    );
    assert_eq!(
        TrackerRepository::daily_notes(&repository, wednesday).unwrap(),
        vec![
            DailyNote::new(first.id(), wednesday, text("Line 1\nLine 2")),
            DailyNote::new(second.id(), wednesday, text("Planned")),
        ]
    );
    assert_eq!(
        stored_rows(&repository),
        vec![
            (
                first.id().to_string(),
                "2026-12-01".to_owned(),
                "Old".to_owned(),
                12_000_000
            ),
            (
                first.id().to_string(),
                "2026-12-02".to_owned(),
                "Line 1\nLine 2".to_owned(),
                11_000_000
            ),
            (
                second.id().to_string(),
                "2026-12-02".to_owned(),
                "Planned".to_owned(),
                10_000_000
            ),
        ]
    );
}

#[test]
fn a_reviewed_note_is_replaced_and_then_deleted() {
    let repository = repo();
    let task = named_task(1, "first");
    repository.create_task(task.clone()).unwrap();
    let wednesday = day("2026-12-02");
    repository
        .compare_and_set_daily_note(task.id(), wednesday, None, Some(&text("First")), at(10))
        .unwrap();

    repository
        .compare_and_set_daily_note(
            task.id(),
            wednesday,
            Some(&text("First")),
            Some(&text("Second")),
            at(20),
        )
        .unwrap();
    assert_eq!(
        stored_rows(&repository),
        vec![(
            task.id().to_string(),
            "2026-12-02".to_owned(),
            "Second".to_owned(),
            20_000_000
        )]
    );

    let deleted = repository
        .compare_and_set_daily_note(task.id(), wednesday, Some(&text("Second")), None, at(30))
        .unwrap();
    assert_eq!(deleted, None);
    assert!(stored_rows(&repository).is_empty());
}

#[test]
fn a_stale_reviewed_text_changes_nothing() {
    let repository = repo();
    let task = named_task(1, "first");
    repository.create_task(task.clone()).unwrap();
    let wednesday = day("2026-12-02");
    repository
        .compare_and_set_daily_note(task.id(), wednesday, None, Some(&text("Stored")), at(10))
        .unwrap();
    let before = stored_rows(&repository);

    for expected in [None, Some(text("Seen"))] {
        for replacement in [Some(text("Mine")), None] {
            let error = repository
                .compare_and_set_daily_note(
                    task.id(),
                    wednesday,
                    expected.as_ref(),
                    replacement.as_ref(),
                    at(20),
                )
                .unwrap_err();
            assert!(matches!(
                error,
                StorageError::DailyNoteChanged { task_id, date }
                    if task_id == task.id() && date == wednesday
            ));
        }
    }
    let error = repository
        .compare_and_set_daily_note(
            task.id(),
            day("2026-12-03"),
            Some(&text("Stored")),
            Some(&text("Mine")),
            at(20),
        )
        .unwrap_err();
    assert!(matches!(error, StorageError::DailyNoteChanged { .. }));
    assert_eq!(stored_rows(&repository), before);
}

#[test]
fn writing_the_stored_text_again_keeps_its_timestamp() {
    let repository = repo();
    let task = named_task(1, "first");
    repository.create_task(task.clone()).unwrap();
    let wednesday = day("2026-12-02");
    repository
        .compare_and_set_daily_note(task.id(), wednesday, None, Some(&text("Same")), at(10))
        .unwrap();

    let saved = repository
        .compare_and_set_daily_note(
            task.id(),
            wednesday,
            Some(&text("Same")),
            Some(&text("Same")),
            at(20),
        )
        .unwrap();

    assert_eq!(
        saved,
        Some(DailyNote::new(task.id(), wednesday, text("Same")))
    );
    assert_eq!(stored_rows(&repository)[0].3, 10_000_000);
    assert_eq!(
        repository
            .compare_and_set_daily_note(task.id(), day("2026-12-03"), None, None, at(30))
            .unwrap(),
        None
    );
    assert_eq!(stored_rows(&repository).len(), 1);
}

#[test]
fn archived_tasks_keep_and_accept_notes() {
    let repository = repo();
    let task = named_task(1, "first");
    repository.create_task(task.clone()).unwrap();
    repository.archive_task(task.id(), at(5)).unwrap();
    repository
        .compare_and_set_daily_note(
            task.id(),
            day("2026-12-02"),
            None,
            Some(&text("Late")),
            at(10),
        )
        .unwrap();
    assert_eq!(stored_rows(&repository).len(), 1);
}

#[test]
fn a_note_for_an_unknown_task_is_rejected() {
    let repository = repo();
    let error = repository
        .compare_and_set_daily_note(
            task_id(9),
            day("2026-12-02"),
            None,
            Some(&text("x")),
            at(10),
        )
        .unwrap_err();
    assert!(matches!(error, StorageError::TaskNotFound { id } if id == task_id(9)));
    assert_eq!(
        RepositoryError::from(StorageError::DailyNoteChanged {
            task_id: task_id(9),
            date: day("2026-12-02"),
        }),
        RepositoryError::DailyNoteChanged {
            task_id: task_id(9),
            date: day("2026-12-02"),
        }
    );
}

#[test]
fn stored_text_that_breaks_the_domain_rules_is_reported_as_corrupt() {
    let repository = repo();
    let task = named_task(1, "first");
    repository.create_task(task.clone()).unwrap();
    for (date, stored) in [("2026-12-01", " padded "), ("2026-12-02", "a\u{1b}b")] {
        repository
            .connection()
            .execute(
                "INSERT INTO daily_notes (task_id, note_date, text, updated_at_us)
                 VALUES (?1, ?2, ?3, 0)",
                rusqlite::params![task.id().to_string(), date, stored],
            )
            .unwrap();
        let error = repository.daily_notes(day(date)).unwrap_err();
        assert!(matches!(
            error,
            StorageError::CorruptData("daily note text")
        ));
    }
    let error = repository
        .compare_and_set_daily_note(task.id(), day("2026-12-02"), None, None, at(10))
        .unwrap_err();
    assert!(matches!(
        error,
        StorageError::CorruptData("daily note text")
    ));
}

#[test]
fn stored_task_ids_that_are_not_uuids_are_reported() {
    let repository = repo();
    repository
        .connection()
        .execute_batch(
            "PRAGMA foreign_keys = OFF;
             INSERT INTO daily_notes (task_id, note_date, text, updated_at_us)
             VALUES ('not-a-uuid', '2026-12-02', 'x', 0);",
        )
        .unwrap();
    let error = repository.daily_notes(day("2026-12-02")).unwrap_err();
    assert!(matches!(error, StorageError::InvalidId(_)));
}

#[test]
fn the_schema_rejects_rows_that_break_the_note_rules() {
    let repository = repo();
    let task = named_task(1, "first");
    repository.create_task(task.clone()).unwrap();
    let id = task.id().to_string();
    let too_long = "x".repeat(2001);
    let at_limit = "é".repeat(2000);
    for (task_id, date, stored) in [
        (id.as_str(), "2026-12-02", ""),
        (id.as_str(), "2026-12-02", too_long.as_str()),
        (id.as_str(), "2026-12-2", "x"),
        (id.as_str(), "02.12.2026", "x"),
        ("00000000-0000-7000-8000-00000000ffff", "2026-12-02", "x"),
    ] {
        let result = repository.connection().execute(
            "INSERT INTO daily_notes (task_id, note_date, text, updated_at_us)
             VALUES (?1, ?2, ?3, 0)",
            rusqlite::params![task_id, date, stored],
        );
        assert!(result.is_err(), "{date} {} accepted", stored.len());
    }
    repository
        .connection()
        .execute(
            "INSERT INTO daily_notes (task_id, note_date, text, updated_at_us)
             VALUES (?1, '2026-12-02', ?2, 0)",
            rusqlite::params![id, at_limit],
        )
        .unwrap();
}

#[test]
fn a_version_7_database_gains_an_empty_daily_notes_table() {
    let temp = tempfile::tempdir().unwrap();
    let path = temp.path().join("tracker.db");
    {
        let repository = SqliteRepository::open(&path).unwrap();
        repository.create_task(named_task(1, "first")).unwrap();
        revert_to_version_7(&repository);
    }
    let repository = SqliteRepository::open(&path).unwrap();
    assert_eq!(user_version(&repository), LATEST_VERSION);
    assert!(stored_rows(&repository).is_empty());
    assert_eq!(repository.list_tasks().unwrap().len(), 1);
}
