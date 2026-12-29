use jiff::Timestamp;
use jiff::tz::TimeZone;
use std::time::{Duration, Instant};

use crate::screens::{
    AllWorklogsState, InputState, ReportState, Screen, ScreenState, TaskListState, TaskView,
    WorklogHistoryState,
};

use super::Status;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Lifecycle {
    Running,
    Quitting,
}

/// Exclusive screen state, status reporting, process lifecycle, and timezone.
pub(crate) struct ShellState {
    screen: ScreenState,
    status: Status,
    copy_confirmation_deadline: Option<Instant>,
    lifecycle: Lifecycle,
    timezone: TimeZone,
    report_return: Option<ReportState>,
    task_list_return: Option<TaskListState>,
    screen_generation: u64,
    help_is_open: bool,
}

impl ShellState {
    pub(crate) fn new(status: Status, task_list: TaskListState, timezone: TimeZone) -> Self {
        Self {
            screen: ScreenState::TaskList(Box::new(task_list)),
            status,
            copy_confirmation_deadline: None,
            lifecycle: Lifecycle::Running,
            timezone,
            report_return: None,
            task_list_return: None,
            screen_generation: 0,
            help_is_open: false,
        }
    }

    pub(crate) fn is_running(&self) -> bool {
        self.lifecycle == Lifecycle::Running
    }

    pub(crate) fn quit(&mut self) {
        self.lifecycle = Lifecycle::Quitting;
    }

    pub(crate) fn help_is_open(&self) -> bool {
        self.help_is_open
    }

    pub(crate) fn toggle_help(&mut self) {
        self.help_is_open = !self.help_is_open;
    }

    pub(crate) fn status(&self) -> &Status {
        &self.status
    }

    pub(crate) fn info(&mut self, message: impl Into<String>) {
        self.status = Status::Info(message.into());
        self.copy_confirmation_deadline = None;
    }

    pub(crate) fn error(&mut self, message: impl Into<String>) {
        self.status = Status::Error(message.into());
        self.copy_confirmation_deadline = None;
    }

    pub(crate) fn clear_status(&mut self) {
        self.status = Status::Empty;
        self.copy_confirmation_deadline = None;
    }

    pub(crate) fn copied_to_clipboard(&mut self) {
        self.copied_to_clipboard_at(Instant::now());
    }

    fn copied_to_clipboard_at(&mut self, now: Instant) {
        self.status = Status::Info("Copied to clipboard".to_owned());
        self.copy_confirmation_deadline = Some(now + copy_confirmation_duration());
    }

    pub(crate) fn expire_copy_confirmation(&mut self) {
        self.expire_copy_confirmation_at(Instant::now());
    }

    fn expire_copy_confirmation_at(&mut self, now: Instant) {
        if self
            .copy_confirmation_deadline
            .is_some_and(|deadline| now >= deadline)
        {
            self.status = Status::Empty;
            self.copy_confirmation_deadline = None;
        }
    }

    pub(crate) fn screen(&self) -> Screen {
        self.screen.screen()
    }

    pub(crate) fn screen_generation(&self) -> u64 {
        self.screen_generation
    }

    pub(crate) fn screen_state(&self) -> &ScreenState {
        &self.screen
    }

    pub(crate) fn task_list(&self) -> &TaskListState {
        match &self.screen {
            ScreenState::TaskList(state) => state,
            ScreenState::WorklogHistory(state) => state.task_list(),
            ScreenState::Reports(_) => self.task_list_return.as_ref().expect("task list is saved"),
            ScreenState::AllWorklogs(_) => {
                self.task_list_return.as_ref().expect("task list is saved")
            }
        }
    }

    pub(crate) fn task_list_mut(&mut self) -> &mut TaskListState {
        match &mut self.screen {
            ScreenState::TaskList(state) => state,
            ScreenState::WorklogHistory(state) => state.task_list_mut(),
            ScreenState::Reports(_) => self.task_list_return.as_mut().expect("task list is saved"),
            ScreenState::AllWorklogs(_) => {
                self.task_list_return.as_mut().expect("task list is saved")
            }
        }
    }

    pub(crate) fn input_state(&self) -> InputState<'_> {
        match &self.screen {
            ScreenState::TaskList(state) => InputState::TaskList(state),
            ScreenState::WorklogHistory(state) => InputState::WorklogHistory(state),
            ScreenState::Reports(state) => InputState::Reports(state),
            ScreenState::AllWorklogs(state) => InputState::AllWorklogs(state),
        }
    }

    pub(crate) fn history(&self) -> Option<&WorklogHistoryState> {
        match &self.screen {
            ScreenState::TaskList(_) => None,
            ScreenState::WorklogHistory(state) => Some(state),
            ScreenState::Reports(_) => None,
            ScreenState::AllWorklogs(_) => None,
        }
    }

    pub(crate) fn history_mut(&mut self) -> Option<&mut WorklogHistoryState> {
        match &mut self.screen {
            ScreenState::TaskList(_) => None,
            ScreenState::WorklogHistory(state) => Some(state),
            ScreenState::Reports(_) => None,
            ScreenState::AllWorklogs(_) => None,
        }
    }

    pub(crate) fn timezone(&self) -> TimeZone {
        self.timezone.clone()
    }

    pub(crate) fn report(&self) -> Option<&ReportState> {
        match &self.screen {
            ScreenState::Reports(state) => Some(state),
            _ => None,
        }
    }

    pub(crate) fn report_mut(&mut self) -> Option<&mut ReportState> {
        match &mut self.screen {
            ScreenState::Reports(state) => Some(state),
            _ => None,
        }
    }

    pub(crate) fn open_reports(&mut self, now: Timestamp) {
        self.screen_generation = self.screen_generation.wrapping_add(1);
        let previous = std::mem::replace(
            &mut self.screen,
            ScreenState::Reports(Box::new(ReportState::new(now, &self.timezone))),
        );
        let ScreenState::TaskList(list) = previous else {
            unreachable!("task list is open")
        };
        self.task_list_return = Some(*list);
    }

    pub(crate) fn open_all_worklogs(&mut self, state: AllWorklogsState) {
        self.screen_generation = self.screen_generation.wrapping_add(1);
        let previous =
            std::mem::replace(&mut self.screen, ScreenState::AllWorklogs(Box::new(state)));
        match previous {
            ScreenState::TaskList(list) => self.task_list_return = Some(*list),
            ScreenState::Reports(report) => self.report_return = Some(*report),
            _ => unreachable!("worklogs open from top tabs"),
        }
    }

    pub(crate) fn all_worklogs(&self) -> Option<&AllWorklogsState> {
        match &self.screen {
            ScreenState::AllWorklogs(state) => Some(state),
            _ => None,
        }
    }

    pub(crate) fn all_worklogs_mut(&mut self) -> Option<&mut AllWorklogsState> {
        match &mut self.screen {
            ScreenState::AllWorklogs(state) => Some(state),
            _ => None,
        }
    }

    pub(crate) fn leave_all_worklogs_for_reports(&mut self, now: Timestamp) {
        self.screen_generation = self.screen_generation.wrapping_add(1);
        let report = self
            .report_return
            .take()
            .unwrap_or_else(|| ReportState::new(now, &self.timezone));
        self.screen = ScreenState::Reports(Box::new(report));
    }

    pub(crate) fn leave_all_worklogs_for_tasks(&mut self) {
        self.screen_generation = self.screen_generation.wrapping_add(1);
        self.report_return = None;
        self.screen = ScreenState::TaskList(Box::new(
            self.task_list_return.take().expect("task list is saved"),
        ));
    }

    pub(crate) fn leave_reports(&mut self, view: TaskView, first: Option<tracker_domain::TaskId>) {
        self.screen_generation = self.screen_generation.wrapping_add(1);
        let mut list = self.task_list_return.take().expect("task list is saved");
        list.show(view, first);
        self.screen = ScreenState::TaskList(Box::new(list));
    }

    pub(crate) fn open_report_history(&mut self, history: crate::screens::History) {
        self.screen_generation = self.screen_generation.wrapping_add(1);
        let old = std::mem::replace(
            &mut self.screen,
            ScreenState::TaskList(Box::new(TaskListState::new(None))),
        );
        let ScreenState::Reports(report) = old else {
            unreachable!("report is open")
        };
        self.report_return = Some(*report);
        self.screen = ScreenState::WorklogHistory(Box::new(WorklogHistoryState::from_reports(
            TaskListState::new(None),
            history,
        )));
    }

    pub(crate) fn open_history(&mut self, history: crate::screens::History) {
        self.screen_generation = self.screen_generation.wrapping_add(1);
        let screen = std::mem::replace(
            &mut self.screen,
            ScreenState::TaskList(Box::new(TaskListState::new(None))),
        );
        let ScreenState::TaskList(task_list) = screen else {
            unreachable!("history can open only from the task list");
        };
        self.screen =
            ScreenState::WorklogHistory(Box::new(WorklogHistoryState::new(*task_list, history)));
    }

    pub(crate) fn back_to_task_list(&mut self) {
        self.screen_generation = self.screen_generation.wrapping_add(1);
        if let Some(report) = self.report_return.take() {
            self.screen = ScreenState::Reports(Box::new(report));
            return;
        }
        let screen = std::mem::replace(
            &mut self.screen,
            ScreenState::TaskList(Box::new(TaskListState::new(None))),
        );
        let ScreenState::WorklogHistory(history) = screen else {
            unreachable!("the task list is already open");
        };
        self.screen = ScreenState::TaskList(Box::new(history.into_task_list()));
    }
}

fn copy_confirmation_duration() -> Duration {
    #[cfg(debug_assertions)]
    if std::env::var_os("TT_E2E_SHORT_COPY_NOTICE").is_some() {
        return Duration::from_millis(750);
    }
    Duration::from_secs(3)
}

#[cfg(test)]
mod copy_confirmation_tests {
    use super::*;

    fn shell() -> ShellState {
        ShellState::new(Status::Empty, TaskListState::new(None), TimeZone::UTC)
    }

    #[test]
    fn copy_confirmation_expires_after_three_seconds() {
        let mut shell = shell();
        let start = Instant::now();
        shell.copied_to_clipboard_at(start);
        shell.expire_copy_confirmation_at(start + Duration::from_secs(3) - Duration::from_nanos(1));
        assert_eq!(
            shell.status(),
            &Status::Info("Copied to clipboard".to_owned())
        );
        shell.expire_copy_confirmation_at(start + Duration::from_secs(3));
        assert_eq!(shell.status(), &Status::Empty);
    }

    #[test]
    fn another_copy_restarts_the_timeout() {
        let mut shell = shell();
        let start = Instant::now();
        shell.copied_to_clipboard_at(start);
        shell.copied_to_clipboard_at(start + Duration::from_secs(1));
        shell.expire_copy_confirmation_at(start + Duration::from_secs(3));
        assert_eq!(
            shell.status(),
            &Status::Info("Copied to clipboard".to_owned())
        );
        shell.expire_copy_confirmation_at(start + Duration::from_secs(4));
        assert_eq!(shell.status(), &Status::Empty);
    }

    #[test]
    fn another_status_cancels_the_copy_timeout() {
        let mut shell = shell();
        let start = Instant::now();
        shell.copied_to_clipboard_at(start);
        shell.error("Clipboard failed");
        shell.expire_copy_confirmation_at(start + Duration::from_secs(3));
        assert_eq!(
            shell.status(),
            &Status::Error("Clipboard failed".to_owned())
        );
        shell.copied_to_clipboard_at(start);
        shell.info("Task started");
        shell.expire_copy_confirmation_at(start + Duration::from_secs(3));
        assert_eq!(shell.status(), &Status::Info("Task started".to_owned()));
    }
}
