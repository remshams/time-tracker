use super::*;

fn day(raw: &str) -> NoteDate {
    raw.parse().unwrap()
}

fn text(raw: &str) -> DailyNoteText {
    DailyNoteText::new(raw).unwrap()
}

fn application_with(tasks: Vec<Task>) -> (TrackerApplication<MemoryRepository>, MemoryRepository) {
    let repository = MemoryRepository::with_tasks(tasks);
    let application = TrackerApplication::load(repository.clone()).unwrap();
    (application, repository)
}

#[test]
fn saved_notes_are_read_back_for_their_day_only() {
    let alpha = task(1, "alpha");
    let beta = task(2, "beta");
    let (mut application, _) = application_with(vec![beta.clone(), alpha.clone()]);
    let wednesday = day("2026-12-02");

    let saved = application
        .save_daily_note(beta.id(), wednesday, None, Some(&text("Planned")), at(10))
        .unwrap();
    application
        .save_daily_note(alpha.id(), wednesday, None, Some(&text("Reviewed")), at(11))
        .unwrap();
    application
        .save_daily_note(
            alpha.id(),
            day("2026-12-01"),
            None,
            Some(&text("Old")),
            at(12),
        )
        .unwrap();

    assert_eq!(
        saved,
        Some(DailyNote::new(beta.id(), wednesday, text("Planned")))
    );
    let notes = application.daily_notes(wednesday).unwrap();
    assert_eq!(
        notes,
        vec![
            DailyNote::new(alpha.id(), wednesday, text("Reviewed")),
            DailyNote::new(beta.id(), wednesday, text("Planned")),
        ]
    );
}

#[test]
fn a_note_is_replaced_or_deleted_only_with_the_reviewed_text() {
    let alpha = task(1, "alpha");
    let (mut application, _) = application_with(vec![alpha.clone()]);
    let wednesday = day("2026-12-02");
    application
        .save_daily_note(alpha.id(), wednesday, None, Some(&text("First")), at(10))
        .unwrap();

    let replaced = application
        .save_daily_note(
            alpha.id(),
            wednesday,
            Some(&text("First")),
            Some(&text("Second")),
            at(11),
        )
        .unwrap();
    assert_eq!(
        replaced,
        Some(DailyNote::new(alpha.id(), wednesday, text("Second")))
    );

    let deleted = application
        .save_daily_note(alpha.id(), wednesday, Some(&text("Second")), None, at(12))
        .unwrap();
    assert_eq!(deleted, None);
    assert!(application.daily_notes(wednesday).unwrap().is_empty());
}

#[test]
fn a_stale_reviewed_text_is_rejected_as_a_changed_daily_note() {
    let alpha = task(1, "alpha");
    let (mut application, _) = application_with(vec![alpha.clone()]);
    let wednesday = day("2026-12-02");
    application
        .save_daily_note(
            alpha.id(),
            wednesday,
            None,
            Some(&text("Other window")),
            at(10),
        )
        .unwrap();

    for expected in [None, Some(text("What I saw"))] {
        let error = application
            .save_daily_note(
                alpha.id(),
                wednesday,
                expected.as_ref(),
                Some(&text("Mine")),
                at(11),
            )
            .unwrap_err();
        let failure = error.failure();
        assert_eq!(
            failure.category(),
            ApplicationFailureCategory::DailyNoteChanged
        );
        assert_eq!(failure.message(), "Daily note changed in another client");
        assert_eq!(failure.source(), ApplicationFailureSource::Operation);
    }
    assert_eq!(
        application.daily_notes(wednesday).unwrap(),
        vec![DailyNote::new(alpha.id(), wednesday, text("Other window"))]
    );
}

#[test]
fn saving_the_stored_text_again_keeps_the_note() {
    let alpha = task(1, "alpha");
    let (mut application, repository) = application_with(vec![alpha.clone()]);
    let wednesday = day("2026-12-02");
    application
        .save_daily_note(alpha.id(), wednesday, None, Some(&text("Same")), at(10))
        .unwrap();

    let saved = application
        .save_daily_note(
            alpha.id(),
            wednesday,
            Some(&text("Same")),
            Some(&text("Same")),
            at(20),
        )
        .unwrap();

    assert_eq!(
        saved,
        Some(DailyNote::new(alpha.id(), wednesday, text("Same")))
    );
    assert_eq!(repository.0.borrow().daily_notes[0].1, at(10));
}

#[test]
fn deleting_a_missing_note_is_a_no_op() {
    let alpha = task(1, "alpha");
    let (mut application, _) = application_with(vec![alpha.clone()]);
    assert_eq!(
        application
            .save_daily_note(alpha.id(), day("2026-12-02"), None, None, at(10))
            .unwrap(),
        None
    );
}

#[test]
fn a_note_for_an_unknown_task_is_rejected() {
    let (mut application, _) = application_with(vec![task(1, "alpha")]);
    let missing = task(9, "missing").id();
    let error = application
        .save_daily_note(missing, day("2026-12-02"), None, Some(&text("x")), at(10))
        .unwrap_err();
    assert_eq!(
        error.failure().category(),
        ApplicationFailureCategory::TaskNotFound
    );
}

#[test]
fn the_write_timestamp_is_canonicalized_to_microseconds() {
    let alpha = task(1, "alpha");
    let (mut application, repository) = application_with(vec![alpha.clone()]);
    application
        .save_daily_note(
            alpha.id(),
            day("2026-12-02"),
            None,
            Some(&text("x")),
            at_nanos(10, 1_234_567),
        )
        .unwrap();
    assert_eq!(
        repository.0.borrow().daily_notes[0].1,
        at_nanos(10, 1_234_000)
    );
}

#[test]
fn storage_failures_while_saving_or_reading_notes_stay_storage_failures() {
    let alpha = task(1, "alpha");
    let (mut application, repository) = application_with(vec![alpha.clone()]);
    repository.fail_next_write(
        RepositoryError::Backend {
            message: "disk full".to_owned(),
        },
        None,
    );
    let error = application
        .save_daily_note(
            alpha.id(),
            day("2026-12-02"),
            None,
            Some(&text("x")),
            at(10),
        )
        .unwrap_err();
    assert_eq!(error.failure().source(), ApplicationFailureSource::Storage);
    assert_eq!(error.failure().message(), "Storage error");

    repository.0.borrow_mut().fail_reads = true;
    let error = application.daily_notes(day("2026-12-02")).unwrap_err();
    assert_eq!(error.failure().source(), ApplicationFailureSource::Storage);
}
