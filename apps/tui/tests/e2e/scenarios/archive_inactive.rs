//! Bulk archive workflows through the real terminal and storage adapters.

use jiff::{SignedDuration, Timestamp};
use termlens::Key;

use crate::context::TestContext;
use crate::controlled_proxy::Route;
use crate::page::TimeTrackerPage;
use crate::remote::RemoteTestContext;

#[test]
fn bulk_archive_uses_all_active_tasks_and_protects_recent_metadata_or_work() {
    let context = TestContext::new();
    let now = Timestamp::now();
    let old = now - SignedDuration::from_hours(24 * 30);
    {
        let database = context.database();
        database.create_task_at("Dormant planning", old, old);
        database.create_task_at("Dormant review", old, old);
        database.create_task_at(
            "Recently created",
            now - SignedDuration::from_hours(24 * 2),
            now,
        );
        database.create_task_at("Recently renamed", old, now);
        database.create_task_at("Recently tracked", old, old);
        database.create_task_at("Crosses cutoff", old, old);
        database.create_task_at("Still tracking", old, old);
        database.create_worklog(
            "Recently tracked",
            now - SignedDuration::from_hours(24),
            Some(now - SignedDuration::from_hours(23)),
        );
        database.create_worklog(
            "Crosses cutoff",
            now - SignedDuration::from_hours(24 * 15),
            Some(now - SignedDuration::from_hours(24 * 13)),
        );
        database.create_worklog(
            "Still tracking",
            now - SignedDuration::from_hours(24 * 20),
            None,
        );
    }

    let mut tt = context.launch();
    tt.wait_for_first_frame("the active task list", |screen| {
        TimeTrackerPage::new(screen.clone())
            .task_panel()
            .task_names()
            .len()
            == 7
    });
    tt.press_and_wait(Key::Char('/'), "the search field", |screen| {
        TimeTrackerPage::new(screen.clone())
            .task_panel()
            .search_query()
            .as_deref()
            == Some("")
    });
    tt.type_text("Dormant planning");
    tt.press_and_wait(Key::Enter, "the filtered task list", |screen| {
        let page = TimeTrackerPage::new(screen.clone());
        page.task_panel().task_names() == ["Dormant planning".to_owned()]
    });

    let preview = tt.press_and_wait(Key::Char('D'), "the bulk archive preview", |screen| {
        let text = TimeTrackerPage::new(screen.clone()).visible_text();
        text.contains("Archive inactive tasks") && text.contains("2 active tasks inactive")
    });
    assert!(
        preview.visible_text().contains("regardless of search"),
        "the dialog explains its scope:\n{}",
        preview.screen()
    );
    assert!(
        preview.visible_text().contains("Dormant planning")
            || preview.visible_text().contains("Dormant review"),
        "the preview shows an eligible task name:\n{}",
        preview.screen()
    );
    tt.press_and_wait(Key::Esc, "the cancelled archive", |screen| {
        !TimeTrackerPage::new(screen.clone())
            .visible_text()
            .contains("Archive inactive tasks")
    });
    assert!(
        context.database().tasks().iter().all(|task| !task.archived),
        "cancel must not change any task"
    );

    tt.press_and_wait(
        Key::Char('D'),
        "the reopened bulk archive preview",
        |screen| {
            TimeTrackerPage::new(screen.clone())
                .visible_text()
                .contains("2 active tasks inactive")
        },
    );
    tt.press_and_wait(Key::Enter, "the archived tasks", |screen| {
        let page = TimeTrackerPage::new(screen.clone());
        page.status_bar().text().contains("2")
            && !page.visible_text().contains("Archive inactive tasks")
    });
    tt.quit().assert_clean_exit();

    let database = context.database();
    for name in ["Dormant planning", "Dormant review"] {
        assert!(database.task_by_name(name).unwrap().archived, "{name}");
    }
    for name in [
        "Recently created",
        "Recently renamed",
        "Recently tracked",
        "Crosses cutoff",
        "Still tracking",
    ] {
        assert!(!database.task_by_name(name).unwrap().archived, "{name}");
    }
    assert_eq!(
        database.active_worklog_task_name().as_deref(),
        Some("Still tracking")
    );
}

#[test]
fn remote_bulk_archive_uses_server_storage() {
    let mut context = RemoteTestContext::new_without_server();
    let now = Timestamp::now();
    {
        let database = context.server_database();
        database.create_task_at(
            "Old remote task",
            now - SignedDuration::from_hours(24 * 30),
            now - SignedDuration::from_hours(24 * 30),
        );
        database.create_task_at("New remote task", now - SignedDuration::from_hours(24), now);
        database.create_task_at(
            "Recently renamed remote task",
            now - SignedDuration::from_hours(24 * 30),
            now,
        );
    }
    context.start();
    let mut tt = context.launch();
    tt.wait_for_first_frame("the server tasks", |screen| {
        TimeTrackerPage::new(screen.clone())
            .task_panel()
            .task_names()
            .len()
            == 3
    });
    tt.press_and_wait(Key::Char('D'), "the remote archive preview", |screen| {
        TimeTrackerPage::new(screen.clone())
            .visible_text()
            .contains("1 active task inactive")
    });
    tt.press_and_wait(Key::Char('y'), "the remote bulk archive", |screen| {
        let page = TimeTrackerPage::new(screen.clone());
        page.status_bar().text().contains("1") && page.task_panel().task_names().len() == 2
    });
    tt.quit().assert_clean_exit();

    let database = context.server_database();
    assert!(database.task_by_name("Old remote task").unwrap().archived);
    assert!(!database.task_by_name("New remote task").unwrap().archived);
    assert!(
        !database
            .task_by_name("Recently renamed remote task")
            .unwrap()
            .archived
    );
    assert!(!context.local_database_path().exists());
}

#[test]
fn remote_bulk_archive_cannot_be_cancelled_after_confirmation() {
    let mut context = RemoteTestContext::new_without_server();
    let now = Timestamp::now();
    context.server_database().create_task_at(
        "Old remote note",
        now - SignedDuration::from_hours(24 * 30),
        now - SignedDuration::from_hours(24 * 30),
    );
    context.start();
    let proxy = context.proxy();
    let mut tt = context.launch_through(&proxy);
    tt.wait_for_first_frame("the old server task", |screen| {
        TimeTrackerPage::new(screen.clone())
            .task_panel()
            .task_names()
            == ["Old remote note".to_owned()]
    });
    tt.press_and_wait(Key::Char('D'), "the archive preview", |screen| {
        TimeTrackerPage::new(screen.clone())
            .visible_text()
            .contains("1 active task inactive")
    });
    proxy.hold(Route::ArchiveInactive);
    tt.press(Key::Enter);
    proxy.wait_for_request();
    tt.wait_for("the archive in progress", |screen| {
        TimeTrackerPage::new(screen.clone())
            .visible_text()
            .contains("Archiving inactive tasks")
    });
    tt.press(Key::Esc);
    tt.press(Key::Enter);
    tt.resize_and_wait(
        100,
        35,
        "the archive still in progress after keys",
        |screen| {
            let page = TimeTrackerPage::new(screen.clone());
            page.size() == (100, 35) && page.visible_text().contains("Archiving inactive tasks")
        },
    );
    assert!(
        tt.page()
            .visible_text()
            .contains("Archiving inactive tasks"),
        "the accepted write cannot be canceled"
    );
    proxy.release();
    proxy.wait_for_delivery();
    tt.wait_for("the completed archive", |screen| {
        let page = TimeTrackerPage::new(screen.clone());
        page.status_bar().text() == "Archived 1 inactive task"
            && !page.visible_text().contains("Archiving inactive tasks")
    });
    assert_eq!(proxy.request_count(), 1, "confirmation sends one write");
    tt.quit().assert_clean_exit();
    assert!(
        context
            .server_database()
            .task_by_name("Old remote note")
            .unwrap()
            .archived
    );
}
