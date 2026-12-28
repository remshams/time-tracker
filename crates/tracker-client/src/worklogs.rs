use crate::TrackerBackend;
use jiff::Timestamp;
use tracker_application::worklog_correction::{
    end_before_neighbor, neighbor_range, start_after_neighbor,
};
use tracker_application::{
    ApplicationError, GlobalWorklogCursor, GlobalWorklogPage, TaskWorklog, WorklogCursor,
    WorklogPage,
};
use tracker_domain::{TaskId, Worklog, WorklogId, WorklogSplitMove, WorklogTimes};

impl TrackerBackend {
    pub async fn worklogs_for_task(
        &mut self,
        task_id: TaskId,
        after: Option<&WorklogCursor>,
    ) -> Result<WorklogPage, ApplicationError> {
        match self {
            Self::Local(application) => application.worklogs_for_task(task_id, after),
            Self::Remote(application) => application.worklogs_for_task(task_id, after).await,
        }
    }

    pub async fn all_worklogs(
        &mut self,
        after: Option<&GlobalWorklogCursor>,
    ) -> Result<GlobalWorklogPage, ApplicationError> {
        match self {
            Self::Local(application) => application.all_worklogs(after),
            Self::Remote(application) => application.all_worklogs(after).await,
        }
    }

    /// Every worklog that overlaps `[from, to)`, across all tasks, with its task.
    pub(crate) async fn worklogs_in_range(
        &mut self,
        from: Timestamp,
        to: Timestamp,
    ) -> Result<Vec<TaskWorklog>, ApplicationError> {
        match self {
            Self::Local(application) => application.worklogs_in_range(from, to),
            Self::Remote(application) => application.worklogs_in_range(from, to).await,
        }
    }

    pub async fn move_worklog(
        &mut self,
        id: WorklogId,
        expected_source: TaskId,
        expected: WorklogTimes,
        destination: TaskId,
    ) -> Result<Worklog, ApplicationError> {
        match self {
            Self::Local(application) => {
                application.move_worklog(id, expected_source, expected, destination)
            }
            Self::Remote(application) => {
                application
                    .move_worklog(id, expected_source, expected, destination)
                    .await
            }
        }
    }

    /// Splits the reviewed worklog at `at`; the later half gets `later_id`.
    pub async fn split_worklog(
        &mut self,
        reviewed: &Worklog,
        at: Timestamp,
        later_id: WorklogId,
        movement: Option<WorklogSplitMove>,
        occurred_at: Timestamp,
    ) -> Result<(Worklog, Worklog), ApplicationError> {
        match self {
            Self::Local(application) => {
                application.split_worklog(reviewed, at, later_id, movement, occurred_at)
            }
            Self::Remote(application) => {
                application
                    .split_worklog(reviewed, at, later_id, movement, occurred_at)
                    .await
            }
        }
    }

    /// The times to store when the user chose `start` or `end` for a worklog
    /// of `task_id`, each `None` when it stays as it is. A whole minute in
    /// which the task's previous worklog ends or its next one starts becomes
    /// that instant. Ask before a correction, and preview and send the result.
    pub async fn close_worklog_gaps(
        &mut self,
        id: WorklogId,
        task_id: TaskId,
        start: Option<Timestamp>,
        end: Option<Timestamp>,
    ) -> Result<(Option<Timestamp>, Option<Timestamp>), ApplicationError> {
        let mut closed = (start, end);
        if let Some(chosen) = start {
            let neighbors = self.neighbors_in_minute(id, task_id, chosen).await?;
            closed.0 = Some(start_after_neighbor(chosen, &neighbors));
        }
        if let Some(chosen) = end {
            let neighbors = self.neighbors_in_minute(id, task_id, chosen).await?;
            closed.1 = Some(end_before_neighbor(chosen, &neighbors));
        }
        Ok(closed)
    }

    /// The task's other worklogs in the `chosen` minute.
    async fn neighbors_in_minute(
        &mut self,
        id: WorklogId,
        task_id: TaskId,
        chosen: Timestamp,
    ) -> Result<Vec<WorklogTimes>, ApplicationError> {
        let (from, to) = neighbor_range(chosen);
        let worklogs = self.worklogs_in_range(from, to).await?;
        Ok(worklogs
            .iter()
            .map(|item| &item.worklog)
            .filter(|worklog| worklog.task_id() == task_id && worklog.id() != id)
            .map(Worklog::times)
            .collect())
    }

    pub async fn correct_worklog(
        &mut self,
        id: WorklogId,
        expected: WorklogTimes,
        replacement: WorklogTimes,
        occurred_at: Timestamp,
    ) -> Result<Worklog, ApplicationError> {
        match self {
            Self::Local(application) => {
                application.correct_worklog(id, expected, replacement, occurred_at)
            }
            Self::Remote(application) => {
                application
                    .correct_worklog(id, expected, replacement, occurred_at)
                    .await
            }
        }
    }

    pub async fn delete_completed_worklog(
        &mut self,
        id: WorklogId,
        expected_task: TaskId,
        expected: WorklogTimes,
    ) -> Result<Worklog, ApplicationError> {
        match self {
            Self::Local(application) => {
                application.delete_completed_worklog(id, expected_task, expected)
            }
            Self::Remote(application) => {
                application
                    .delete_completed_worklog(id, expected_task, expected)
                    .await
            }
        }
    }
}
