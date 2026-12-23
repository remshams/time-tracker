//! Task tabs and worklog breadcrumb scenarios.

use termlens::Key;

use crate::context::TestContext;
use crate::page::TimeTrackerPage;

#[test]
fn task_tabs_and_worklog_breadcrumb_keep_the_source_view_visible() {
    let context = TestContext::new();
    {
        let database = context.database();
        database.create_task("Build tools");
        database.create_task("Past project");
        database.archive_task("Past project");
    }

    let mut tt = context.launch();
    tt.wait_for_first_frame("the active tab", |screen| {
        let page = TimeTrackerPage::new(screen.clone());
        page.task_panel().shows_active_tasks()
            && page.task_panel().selected_tab_is_highlighted()
            && page.task_panel().task_names() == ["Build tools".to_owned()]
    });
    tt.resize_and_wait(60, 20, "the compact active tab", |screen| {
        let page = TimeTrackerPage::new(screen.clone());
        page.size() == (60, 20)
            && page.task_panel().shows_active_tasks()
            && page.task_panel().selected_tab_is_highlighted()
            && page.task_panel().frame_corners_fit_current_geometry()
            && page.task_panel().shows_ordering("recently worked")
    });

    tt.press_and_wait(Key::Enter, "the active worklog breadcrumb", |screen| {
        let page = TimeTrackerPage::new(screen.clone());
        let history = page.worklog_history_panel();
        history.is_shown()
            && history.source_view() == Some("Active")
            && history.task_name() == "Build tools"
            && page.footer().text().contains("esc back")
    });
    tt.press_and_wait(Key::Esc, "the restored active tab", |screen| {
        let page = TimeTrackerPage::new(screen.clone());
        page.task_panel().shows_active_tasks()
            && page.task_panel().selected_tab_is_highlighted()
            && page.task_panel().selected_index() == Some(0)
    });

    tt.press_and_wait(Key::Tab, "the archived tab", |screen| {
        let page = TimeTrackerPage::new(screen.clone());
        page.task_panel().shows_archived_tasks()
            && page.task_panel().selected_tab_is_highlighted()
            && page.task_panel().task_names() == ["Past project".to_owned()]
    });
    tt.press_and_wait(Key::Enter, "the archived worklog breadcrumb", |screen| {
        let page = TimeTrackerPage::new(screen.clone());
        let history = page.worklog_history_panel();
        history.is_shown()
            && history.source_view() == Some("Archived")
            && history.task_name() == "Past project"
    });
    tt.press_and_wait(Key::Esc, "the restored archived tab", |screen| {
        let page = TimeTrackerPage::new(screen.clone());
        page.task_panel().shows_archived_tasks()
            && page.task_panel().selected_tab_is_highlighted()
            && page.task_panel().selected_index() == Some(0)
    });
    tt.press_and_wait(Key::Tab, "the worklogs tab", |screen| {
        let page = TimeTrackerPage::new(screen.clone());
        page.task_panel().shows_worklogs() && page.task_panel().selected_tab_is_highlighted()
    });
    tt.press_and_wait(Key::Tab, "the reports tab", |screen| {
        let page = TimeTrackerPage::new(screen.clone());
        page.task_panel().shows_reports() && page.task_panel().selected_tab_is_highlighted()
    });
    tt.press_and_wait(
        Key::Tab,
        "the active tab after wrapping forward",
        |screen| {
            let page = TimeTrackerPage::new(screen.clone());
            page.task_panel().shows_active_tasks()
                && page.task_panel().selected_tab_is_highlighted()
        },
    );
    tt.press_and_wait(
        Key::BackTab,
        "the reports tab after wrapping back",
        |screen| {
            let page = TimeTrackerPage::new(screen.clone());
            page.task_panel().shows_reports() && page.task_panel().selected_tab_is_highlighted()
        },
    );
    tt.press_and_wait(Key::BackTab, "the worklogs tab", |screen| {
        let page = TimeTrackerPage::new(screen.clone());
        page.task_panel().shows_worklogs() && page.task_panel().selected_tab_is_highlighted()
    });
    tt.press_and_wait(Key::BackTab, "the archived tab", |screen| {
        let page = TimeTrackerPage::new(screen.clone());
        page.task_panel().shows_archived_tasks() && page.task_panel().selected_tab_is_highlighted()
    });
    tt.press_and_wait(Key::BackTab, "the active tab again", |screen| {
        let page = TimeTrackerPage::new(screen.clone());
        page.task_panel().shows_active_tasks() && page.task_panel().selected_tab_is_highlighted()
    });
    tt.quit().assert_clean_exit();
}
