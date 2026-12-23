//! Archive and restore scenarios.

use termlens::Key;

use crate::context::TestContext;
use crate::page::TimeTrackerPage;

#[test]
fn tt_archives_across_a_relaunch_restores_and_persists_the_round_trip() {
    let context = TestContext::new_with_tasks();
    let mut tt = context.launch();
    tt.wait_for_first_frame("the first frame", |screen| {
        let page = TimeTrackerPage::new(screen.clone());
        screen.contains("Write release notes") && page.status_bar().text().is_empty()
    });

    // Archive the selected task through its confirmation dialog.
    let page = tt.press_and_wait(Key::Char('d'), "the archive confirmation", |screen| {
        TimeTrackerPage::new(screen.clone())
            .archive_dialog()
            .is_some_and(|dialog| dialog.question() == "Archive \"Write release notes\"?")
    });
    let dialog = page.archive_dialog().expect("the archive dialog is open");
    assert_eq!(dialog.question(), "Archive \"Write release notes\"?");
    let page = tt.press_and_wait(Key::Char('y'), "the archived status", |screen| {
        let page = TimeTrackerPage::new(screen.clone());
        page.status_bar().text() == "Archived \"Write release notes\""
            && page.task_panel().task_names()
                == [
                    "Fix the coffee machine".to_owned(),
                    "Plan Friday's demo".to_owned(),
                ]
    });
    assert_eq!(page.status_bar().text(), "Archived \"Write release notes\"");
    assert!(
        page.task_panel().task_names().len() == 2,
        "the archived task left the active list:\n{}",
        page.screen()
    );

    tt.exit_with(Key::Char('q')).assert_clean_exit();

    let database = context.database();
    let mut tasks = database.tasks();
    tasks.sort_by(|left, right| left.name.cmp(&right.name));
    assert_eq!(tasks.len(), 3);
    assert_eq!(tasks[2].name, "Write release notes");
    assert!(tasks[2].archived, "the archived task stayed archived");
    assert!(!tasks[0].archived && !tasks[1].archived);

    // A relaunch keeps the archived task out of the active list.
    let mut tt = context.launch();
    let page = tt.wait_for_first_frame("the relaunched task list", |screen| {
        let page = TimeTrackerPage::new(screen.clone());
        page.task_panel().task_names()
            == [
                "Fix the coffee machine".to_owned(),
                "Plan Friday's demo".to_owned(),
            ]
    });
    assert_eq!(
        page.task_panel().task_names(),
        [
            "Fix the coffee machine".to_owned(),
            "Plan Friday's demo".to_owned()
        ],
        "the archived task stayed archived across the restart:\n{}",
        page.screen()
    );

    // Switch to the archived view and restore the task.
    let page = tt.press_and_wait(Key::Tab, "the archived view", |screen| {
        let page = TimeTrackerPage::new(screen.clone());
        page.task_panel().shows_archived_tasks()
            && page.task_panel().task_names() == ["Write release notes".to_owned()]
            && page.footer().hints_open_history()
            && page.footer().hints_unarchive()
    });
    assert!(
        page.footer().hints_open_history(),
        "the archived footer names the worklog-history shortcut:\n{}",
        page.screen()
    );
    assert!(
        page.footer().hints_unarchive(),
        "the archived footer names the unarchive key:\n{}",
        page.screen()
    );
    let page = tt.press_and_wait(Key::Char('u'), "the restored status", |screen| {
        let page = TimeTrackerPage::new(screen.clone());
        page.status_bar().text() == "Restored \"Write release notes\""
            && page.task_panel().empty_hint().as_deref() == Some("No archived tasks.")
    });
    assert_eq!(
        page.task_panel().empty_hint().as_deref(),
        Some("No archived tasks."),
        "the archived list emptied:\n{}",
        page.screen()
    );
    assert_eq!(page.status_bar().text(), "Restored \"Write release notes\"");

    tt.quit().assert_clean_exit();

    // The archive and the unarchive both went through the real SQLite
    // adapter and ended where they started.
    let database = context.database();
    let tasks = database.tasks();
    assert_eq!(tasks.len(), 3);
    assert!(tasks.iter().all(|task| !task.archived));
    assert_eq!(database.active_worklog_task_name(), None);
}
