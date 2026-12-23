//! Worklog correction scenarios.

use std::collections::HashSet;

use jiff::civil::datetime;
use jiff::tz::TimeZone;
use jiff::{SignedDuration, Timestamp};
use termlens::Key;

use crate::context::TestContext;
use crate::page::TimeTrackerPage;

fn at(hour: i8, minute: i8) -> Timestamp {
    TimeZone::UTC
        .to_timestamp(datetime(2025, 7, 12, hour, minute, 0, 0))
        .unwrap()
}

/// `timestamp` with its second of the minute set to 0.
fn at_second_zero(timestamp: Timestamp) -> Timestamp {
    timestamp - SignedDuration::from_secs(timestamp.as_second().rem_euclid(60))
}

fn correction_text(timestamp: Timestamp) -> String {
    timestamp.strftime("%Y-%m-%d %H:%M").to_string()
}

fn open_history(tt: &mut crate::driver::TuiDriver, task_name: &str) -> TimeTrackerPage {
    tt.wait_for_first_frame("the seeded task", |screen| {
        let page = TimeTrackerPage::new(screen.clone());
        page.task_panel().task_names() == [task_name.to_owned()]
            && page.task_panel().selected_index() == Some(0)
    });
    tt.press_and_wait(Key::Enter, "the task history", |screen| {
        let page = TimeTrackerPage::new(screen.clone());
        page.worklog_history_panel().is_shown()
            && page.worklog_history_panel().task_name() == task_name
    })
}

#[test]
fn completed_worklog_correction_persists_and_refreshes_history() {
    let context = TestContext::new();
    let database = context.database();
    database.create_task("Release review");
    // Seed the older worklog first: a start before a later stored worklog
    // would overlap it while it runs.
    database.create_worklog("Release review", at(8, 0), Some(at(8, 30)));
    let original = database.create_worklog("Release review", at(10, 0), Some(at(12, 0)));

    let mut tt = context.launch();
    open_history(&mut tt, "Release review");
    let page = tt.press_and_wait(Key::Char('e'), "the correction dialog", |screen| {
        let page = TimeTrackerPage::new(screen.clone());
        page.correction_dialog().is_some()
    });
    assert!(page.footer().text().contains("tab/S-tab"));

    let page = tt.press_and_wait(Key::Char('j'), "the minute adjustment", |screen| {
        let page = TimeTrackerPage::new(screen.clone());
        page.status_bar().text() == "Adjusted timestamp" && page.correction_dialog().is_some()
    });
    assert_eq!(
        page.correction_dialog().unwrap().start_text(),
        "2025-07-12 10:05"
    );
    tt.press_and_wait(Key::Tab, "the end correction field", |screen| {
        let page = TimeTrackerPage::new(screen.clone());
        page.correction_dialog()
            .is_some_and(|dialog| dialog.focused_field() == "End")
    });

    tt.press_and_wait(Key::Char('K'), "the hour adjustment", |screen| {
        let page = TimeTrackerPage::new(screen.clone());
        page.correction_dialog()
            .is_some_and(|dialog| dialog.end_text().as_deref() == Some("2025-07-12 11:00"))
    });
    let page = tt.press_and_wait(Key::Enter, "the corrected history", |screen| {
        let page = TimeTrackerPage::new(screen.clone());
        let panel = page.worklog_history_panel();
        panel.is_shown()
            && page.correction_dialog().is_none()
            && page.status_bar().text() == "Corrected worklog"
            && panel.row_count() == 2
            && panel.row(0).start_text() == "2025-07-12 10:05"
            && panel.row(0).duration_text() == "00:55:00"
            && panel.row(1).start_text() == "2025-07-12 08:00"
    });
    assert_eq!(page.worklog_history_panel().selected_index(), Some(0));

    let corrected = context.database().worklogs_for_task("Release review");
    let stored = corrected
        .iter()
        .find(|worklog| worklog.id == original.id)
        .unwrap();
    assert_eq!(stored.id, original.id);
    assert_eq!(stored.task_id, original.task_id);
    assert_eq!(stored.task_name, original.task_name);
    assert_eq!(stored.start, at(10, 5));
    assert_eq!(stored.end, Some(at(11, 0)));
    tt.quit().assert_clean_exit();
}

#[test]
fn timezone_override_renders_local_minutes_and_saves_utc() {
    let context = TestContext::new();
    let database = context.database();
    database.create_task("Timezone review");
    let original = database.create_worklog("Timezone review", at(14, 30), Some(at(15, 0)));

    let mut tt = context.launch_in_timezone("America/New_York");
    let page = open_history(&mut tt, "Timezone review");
    let row = page.worklog_history_panel().row(0);
    assert_eq!(row.start_text(), "2025-07-12 10:30");
    assert_eq!(row.end_text(), "2025-07-12 11:00");

    let page = tt.press_and_wait(Key::Char('e'), "the local correction dialog", |screen| {
        let page = TimeTrackerPage::new(screen.clone());
        page.correction_dialog().is_some_and(|dialog| {
            dialog.start_text() == "2025-07-12 10:30"
                && dialog.end_text().as_deref() == Some("2025-07-12 11:00")
        })
    });
    assert_eq!(
        page.correction_dialog().unwrap().start_text(),
        "2025-07-12 10:30"
    );

    tt.press_and_wait(Key::Char('j'), "the adjusted local minute", |screen| {
        TimeTrackerPage::new(screen.clone())
            .correction_dialog()
            .is_some_and(|dialog| dialog.start_text() == "2025-07-12 10:35")
    });
    tt.press_and_wait(Key::Enter, "the corrected local history", |screen| {
        let page = TimeTrackerPage::new(screen.clone());
        let row = page.worklog_history_panel().row(0);
        page.status_bar().text() == "Corrected worklog"
            && row.start_text() == "2025-07-12 10:35"
            && row.end_text() == "2025-07-12 11:00"
    });

    let stored = context
        .database()
        .worklogs_for_task("Timezone review")
        .into_iter()
        .find(|worklog| worklog.id == original.id)
        .expect("the corrected worklog must remain stored");
    assert_eq!(stored.start, at(14, 35));
    assert_eq!(stored.end, Some(at(15, 0)));
    tt.quit().assert_clean_exit();
}

#[test]
fn active_worklog_start_correction_keeps_tracking_and_reanchors_timers() {
    let context = TestContext::new();
    let database = context.database();
    database.create_task("Live review");
    let start = Timestamp::new(Timestamp::now().as_second() - 600, 0)
        .expect("the active fixture timestamp must be valid");
    let original = database.create_worklog("Live review", start, None);

    let mut tt = context.launch();
    open_history(&mut tt, "Live review");
    tt.press_and_wait(Key::Char('e'), "the active correction dialog", |screen| {
        let page = TimeTrackerPage::new(screen.clone());
        page.correction_dialog()
            .is_some_and(|dialog| dialog.end_text().is_none() && dialog.focused_field() == "Start")
    });
    let page = tt.press_and_wait(Key::Char('j'), "the active minute adjustment", |screen| {
        let page = TimeTrackerPage::new(screen.clone());
        page.status_bar().text() == "Adjusted timestamp" && page.correction_dialog().is_some()
    });
    assert_eq!(
        page.correction_dialog().unwrap().start_text(),
        correction_text(start + SignedDuration::from_mins(5))
    );
    assert!(page.correction_dialog().unwrap().end_text().is_none());
    let page = tt.press_and_wait(Key::Enter, "the reanchored active history", |screen| {
        let page = TimeTrackerPage::new(screen.clone());
        let header = page.header().active_task();
        let row = page.worklog_history_panel().row(0);
        header.is_some_and(|active| active.name() == "Live review")
            && row.is_running()
            && row.duration_is_hhmmss()
            && page.status_bar().text() == "Corrected worklog"
            && page.correction_dialog().is_none()
    });
    let header_seconds = page
        .header()
        .active_task()
        .unwrap()
        .elapsed_seconds()
        .unwrap();
    let row_seconds = page
        .worklog_history_panel()
        .row(0)
        .duration_seconds()
        .unwrap();
    assert!(header_seconds.abs_diff(row_seconds) <= 1);
    let after = context.database().active_worklog().unwrap();
    assert_eq!(after.id, original.id);
    assert_eq!(after.task_id, original.task_id);
    assert_eq!(
        after.start,
        at_second_zero(start + SignedDuration::from_mins(5)),
        "the adjusted local minute is stored at second 00",
    );
    assert!(after.end.is_none());
    tt.quit().assert_clean_exit();
}

#[test]
fn older_page_load_after_another_client_changes_start_reloads_newest_page() {
    let context = TestContext::new();
    let base = at(9, 0);
    {
        let database = context.database();
        database.create_task("History correction");
        for minute in 0..102 {
            let start = base + SignedDuration::from_mins(minute);
            database.create_worklog(
                "History correction",
                start,
                Some(start + SignedDuration::from_secs(30)),
            );
        }
    }
    let oldest = context
        .database()
        .worklogs_for_task("History correction")
        .into_iter()
        .find(|worklog| worklog.start == base)
        .expect("the oldest worklog must be stored");

    let mut tt = context.launch();
    open_history(&mut tt, "History correction");
    tt.press_and_wait(Key::Char('o'), "the older history page", |screen| {
        let page = TimeTrackerPage::new(screen.clone());
        page.status_bar().text() == "Loaded 50 older worklogs"
    });

    context.database().correct_worklog_start(&oldest, at(12, 0));

    let page = tt.press_and_wait(Key::Char('o'), "the refreshed newest page", |screen| {
        let page = TimeTrackerPage::new(screen.clone());
        let panel = page.worklog_history_panel();
        panel.is_shown()
            && page.status_bar().text() == "History changed and was refreshed"
            && panel.row(0).start_text() == "2025-07-12 12:00"
    });
    let starts: Vec<String> = (0..page.worklog_history_panel().row_count())
        .map(|index| page.worklog_history_panel().row(index).start_text())
        .collect();
    let unique: HashSet<&String> = starts.iter().collect();
    assert_eq!(unique.len(), starts.len());
    assert_eq!(
        starts
            .iter()
            .filter(|start| **start == "2025-07-12 12:00")
            .count(),
        1
    );
    assert!(!starts.contains(&"2025-07-12 09:51".to_owned()));

    tt.quit().assert_clean_exit();
}
