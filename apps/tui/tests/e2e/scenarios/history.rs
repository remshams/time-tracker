//! Worklog-history scenarios.

use jiff::Timestamp;
use jiff::civil::datetime;
use jiff::tz::TimeZone;
use termlens::Key;

use crate::context::TestContext;
use crate::page::TimeTrackerPage;

fn at(year: i16, month: i8, day: i8, hour: i8, minute: i8, second: i8) -> Timestamp {
    TimeZone::UTC
        .to_timestamp(datetime(year, month, day, hour, minute, second, 0))
        .unwrap()
}

#[test]
fn selected_task_history_lists_completed_worklogs_newest_first() {
    let context = TestContext::new();
    {
        let database = context.database();
        database.create_task("Customer migration");
        database.create_worklog(
            "Customer migration",
            at(2025, 1, 15, 8, 0, 0),
            Some(at(2025, 1, 15, 8, 45, 30)),
        );
        database.create_worklog(
            "Customer migration",
            at(2025, 6, 20, 14, 30, 0),
            Some(at(2025, 6, 20, 16, 2, 3)),
        );
    }

    let mut tt = context.launch();
    tt.wait_for_first_frame("the custom task list", |screen| {
        let page = TimeTrackerPage::new(screen.clone());
        page.header().is_idle()
            && page.task_panel().task_names() == ["Customer migration".to_owned()]
            && page.task_panel().selected_index() == Some(0)
    });

    let page = tt.press_and_wait(Key::Enter, "the completed worklog history", |screen| {
        let page = TimeTrackerPage::new(screen.clone());
        let panel = page.worklog_history_panel();
        panel.is_shown()
            && panel.task_name() == "Customer migration"
            && panel.row_count() == 2
            && panel.row(0).start_text() == "2025-06-20 14:30"
            && panel.row(0).end_text() == "2025-06-20 16:02"
            && panel.row(0).duration_text() == "01:32:03"
            && panel.row(1).start_text() == "2025-01-15 08:00"
            && panel.row(1).end_text() == "2025-01-15 08:45"
            && panel.row(1).duration_text() == "00:45:30"
            && panel.selected_index() == Some(0)
            && page.footer().hints_history()
    });
    let panel = page.worklog_history_panel();
    assert_eq!(panel.title(), "Active › Customer migration › Worklogs");
    assert_eq!(panel.task_name(), "Customer migration");
    assert_eq!(panel.row_count(), 2);
    assert_eq!(panel.row(0).start_text(), "2025-06-20 14:30");
    assert_eq!(panel.row(0).end_text(), "2025-06-20 16:02");
    assert_eq!(panel.row(0).duration_text(), "01:32:03");
    assert_eq!(panel.row(1).start_text(), "2025-01-15 08:00");
    assert_eq!(panel.row(1).end_text(), "2025-01-15 08:45");
    assert_eq!(panel.row(1).duration_text(), "00:45:30");

    tt.press_and_wait(Key::Char('j'), "the older history row", |screen| {
        TimeTrackerPage::new(screen.clone())
            .worklog_history_panel()
            .selected_index()
            == Some(1)
    });
    tt.press(Key::Char('g'));
    tt.press_and_wait(Key::Char('g'), "the first row with gg", |screen| {
        TimeTrackerPage::new(screen.clone())
            .worklog_history_panel()
            .selected_index()
            == Some(0)
    });
    tt.press_and_wait(Key::Char('G'), "the last row with G", |screen| {
        TimeTrackerPage::new(screen.clone())
            .worklog_history_panel()
            .selected_index()
            == Some(1)
    });
    tt.press_and_wait(Key::Ctrl('u'), "the first row with Ctrl+u", |screen| {
        TimeTrackerPage::new(screen.clone())
            .worklog_history_panel()
            .selected_index()
            == Some(0)
    });
    tt.press_and_wait(Key::Ctrl('d'), "the last row with Ctrl+d", |screen| {
        TimeTrackerPage::new(screen.clone())
            .worklog_history_panel()
            .selected_index()
            == Some(1)
    });

    let page = tt.press_and_wait(Key::Esc, "the same selected task", |screen| {
        let page = TimeTrackerPage::new(screen.clone());
        page.task_panel().shows_active_tasks()
            && page.task_panel().task_names() == ["Customer migration".to_owned()]
            && page.task_panel().selected_index() == Some(0)
            && page.task_panel().row(0).name() == "Customer migration"
    });
    assert_eq!(page.task_panel().row(0).name(), "Customer migration");
    assert!(page.task_panel().row(0).is_selected());

    tt.quit().assert_clean_exit();
}

#[test]
fn active_worklog_appears_running_and_its_duration_advances() {
    let context = TestContext::new();
    let before = {
        let database = context.database();
        database.create_task("Live incident review");
        let start = Timestamp::new(Timestamp::now().as_second() - 3, 0)
            .expect("the active fixture start must be valid");
        database.create_worklog("Live incident review", start, None);
        database
            .active_worklog()
            .expect("the active fixture must be stored")
    };

    let mut tt = context.launch();
    tt.wait_for_first_frame("the recovered active task", |screen| {
        let page = TimeTrackerPage::new(screen.clone());
        page.header().active_task().is_some_and(|active| {
            active.name() == "Live incident review" && active.elapsed_is_hhmmss()
        }) && page.task_panel().task_names() == ["Live incident review".to_owned()]
            && page.task_panel().selected_index() == Some(0)
    });

    let page = tt.press_and_wait(Key::Enter, "the running worklog", |screen| {
        let page = TimeTrackerPage::new(screen.clone());
        let panel = page.worklog_history_panel();
        panel.is_shown()
            && panel.task_name() == "Live incident review"
            && panel.row_count() == 1
            && panel.row(0).is_running()
            && panel.row(0).duration_is_hhmmss()
            && page
                .header()
                .active_task()
                .is_some_and(|active| active.elapsed_is_hhmmss())
    });
    let initial_header_seconds = page
        .header()
        .active_task()
        .and_then(|active| active.elapsed_seconds())
        .expect("the header timer must be valid");
    let initial_row_seconds = page
        .worklog_history_panel()
        .row(0)
        .duration_seconds()
        .expect("the running row timer must be valid");

    let page = tt.wait_for("the running header and row timers to advance", |screen| {
        let page = TimeTrackerPage::new(screen.clone());
        let panel = page.worklog_history_panel();
        panel.is_shown()
            && panel.row_count() == 1
            && panel.row(0).is_running()
            && panel
                .row(0)
                .duration_seconds()
                .is_some_and(|seconds| seconds > initial_row_seconds)
            && page.header().active_task().is_some_and(|active| {
                active
                    .elapsed_seconds()
                    .is_some_and(|seconds| seconds > initial_header_seconds)
            })
    });
    let advanced_header_seconds = page
        .header()
        .active_task()
        .and_then(|active| active.elapsed_seconds())
        .expect("the advanced header timer must be valid");
    let advanced_row_seconds = page
        .worklog_history_panel()
        .row(0)
        .duration_seconds()
        .expect("the advanced row timer must be valid");
    assert!(advanced_header_seconds > initial_header_seconds);
    assert!(advanced_row_seconds > initial_row_seconds);
    assert!(page.worklog_history_panel().row(0).is_running());

    tt.exit_with(Key::Char('q')).assert_clean_exit();

    let after = context
        .database()
        .active_worklog()
        .expect("viewing and quitting must leave the worklog active");
    assert_eq!(after.id, before.id, "the worklog identity changed");
    assert_eq!(after.task_id, before.task_id, "the tracked task changed");
    assert_eq!(after.start, before.start, "the start time changed");
    assert_eq!(after.end, before.end, "the active end time changed");
}

#[test]
fn archived_and_empty_tasks_expose_their_history() {
    let context = TestContext::new();
    let stored_before = {
        let database = context.database();
        database.create_task("Archived audit");
        database.create_worklog(
            "Archived audit",
            at(2025, 4, 8, 10, 0, 0),
            Some(at(2025, 4, 8, 10, 20, 15)),
        );
        database.archive_task("Archived audit");
        database.create_task("Archived backlog");
        database.archive_task("Archived backlog");
        database.tasks()
    };

    let mut tt = context.launch();
    tt.wait_for_first_frame("the empty active view", |screen| {
        let page = TimeTrackerPage::new(screen.clone());
        page.task_panel().shows_active_tasks()
            && page.task_panel().empty_hint().as_deref()
                == Some("No active tasks. Press a to add one.")
    });
    tt.press_and_wait(Key::Tab, "the explicit archived tasks", |screen| {
        let page = TimeTrackerPage::new(screen.clone());
        page.task_panel().shows_archived_tasks()
            && page.task_panel().task_names()
                == ["Archived audit".to_owned(), "Archived backlog".to_owned()]
            && page.task_panel().selected_index() == Some(0)
    });

    let page = tt.press_and_wait(
        Key::Enter,
        "the archived task's completed history",
        |screen| {
            let page = TimeTrackerPage::new(screen.clone());
            let panel = page.worklog_history_panel();
            panel.is_shown()
                && panel.task_name() == "Archived audit"
                && panel.row_count() == 1
                && panel.row(0).start_text() == "2025-04-08 10:00"
                && panel.row(0).end_text() == "2025-04-08 10:20"
                && panel.row(0).duration_text() == "00:20:15"
        },
    );
    assert_eq!(page.worklog_history_panel().row_count(), 1);

    let page = tt.press_and_wait(Key::Esc, "the same archived task", |screen| {
        let page = TimeTrackerPage::new(screen.clone());
        page.task_panel().shows_archived_tasks()
            && page.task_panel().selected_index() == Some(0)
            && page.task_panel().row(0).name() == "Archived audit"
    });
    assert_eq!(page.task_panel().row(0).name(), "Archived audit");

    tt.press_and_wait(
        Key::Char('j'),
        "the archived task without worklogs",
        |screen| {
            let page = TimeTrackerPage::new(screen.clone());
            page.task_panel().selected_index() == Some(1)
                && page.task_panel().row(1).name() == "Archived backlog"
        },
    );
    let page = tt.press_and_wait(Key::Enter, "the archived empty history", |screen| {
        let page = TimeTrackerPage::new(screen.clone());
        let panel = page.worklog_history_panel();
        panel.is_shown()
            && panel.task_name() == "Archived backlog"
            && panel.row_count() == 0
            && panel.empty_hint() == Some("No worklogs yet.")
    });
    assert_eq!(
        page.worklog_history_panel().empty_hint(),
        Some("No worklogs yet.")
    );

    let page = tt.press_and_wait(Key::Esc, "the same empty archived task", |screen| {
        let page = TimeTrackerPage::new(screen.clone());
        page.task_panel().shows_archived_tasks()
            && page.task_panel().selected_index() == Some(1)
            && page.task_panel().row(1).name() == "Archived backlog"
    });
    assert_eq!(page.task_panel().row(1).name(), "Archived backlog");

    tt.quit().assert_clean_exit();
    assert_eq!(
        context.database().tasks(),
        stored_before,
        "viewing archived histories changed task storage"
    );
}
