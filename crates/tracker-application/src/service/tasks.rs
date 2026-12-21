//! Task queries and commands.

use chrono::{DateTime, Utc};
use tracker_domain::{InactivityPeriod, ProjectId, Task, TaskId, TaskName, TrackingError};

use super::{TrackerApplication, canonical_timestamp};
use crate::{ApplicationError, RepositoryError, TaskListItem, TaskOrdering, TrackerRepository};

impl<R: TrackerRepository> TrackerApplication<R> {
    pub fn tasks(&self, ordering: TaskOrdering) -> Vec<TaskListItem> {
        let mut items = self.tasks.clone();
        ordering.sort_items(&mut items);
        items
    }

    pub fn task(&self, id: TaskId) -> Option<&Task> {
        self.task_item(id).map(|TaskListItem { task, .. }| task)
    }

    pub fn task_item(&self, id: TaskId) -> Option<&TaskListItem> {
        self.tasks.iter().find(|item| item.task.id() == id)
    }

    pub fn create_task(
        &mut self,
        name: TaskName,
        occurred_at: DateTime<Utc>,
    ) -> Result<Task, ApplicationError> {
        self.create_task_in_project(name, None, occurred_at)
    }

    /// Creates a task in `project_id`, or in no project for `None`. A missing
    /// or archived project fails and creates nothing.
    pub fn create_task_in_project(
        &mut self,
        name: TaskName,
        project_id: Option<ProjectId>,
        occurred_at: DateTime<Utc>,
    ) -> Result<Task, ApplicationError> {
        let occurred_at = canonical_timestamp(occurred_at);
        self.store_new_task(Task::create_in_project(
            TaskId::generate(),
            name,
            project_id,
            occurred_at,
        ))
    }

    /// Moves a task, and with it all its time, to `project_id`, or out of
    /// any project for `None`. The move carries the project the user saw in
    /// `expected_project_id` and fails with `TaskChanged` when the stored one
    /// differs. Running and archived tasks can move; their worklogs stay as
    /// they are. On failure, refreshes the task list without discarding the
    /// original error.
    pub fn move_task_to_project(
        &mut self,
        id: TaskId,
        expected_project_id: Option<ProjectId>,
        project_id: Option<ProjectId>,
        occurred_at: DateTime<Utc>,
    ) -> Result<Task, ApplicationError> {
        match self.repository.compare_and_move_task_to_project(
            id,
            expected_project_id,
            project_id,
            canonical_timestamp(occurred_at),
        ) {
            Ok(task) => {
                self.replace_task(task.clone());
                Ok(task)
            }
            Err(error) => Err(self.task_failure_with_recovery(error.into())),
        }
    }

    pub fn rename_task(
        &mut self,
        id: TaskId,
        name: TaskName,
        occurred_at: DateTime<Utc>,
    ) -> Result<Task, ApplicationError> {
        let occurred_at = canonical_timestamp(occurred_at);
        // The port changes only the name and its metadata timestamp, so a
        // concurrent archive state survives the write.
        let task = self.repository.rename_task(id, name, occurred_at)?;
        self.replace_task(task.clone());
        Ok(task)
    }

    /// Protects the active task, adopts the stored archive result, and refreshes tracking.
    /// Write failures retain their primary cause if state recovery also fails.
    pub fn archive_task(
        &mut self,
        id: TaskId,
        occurred_at: DateTime<Utc>,
    ) -> Result<Task, ApplicationError> {
        let occurred_at = canonical_timestamp(occurred_at);
        self.refresh_task_list()?;
        self.tracker.ensure_archivable(id)?;
        // The operation preserves unrelated metadata, so a concurrent rename
        // survives the archive.
        match self.repository.archive_task(id, occurred_at) {
            Ok(task) => {
                self.replace_task(task.clone());
                self.refresh_after_task_operation()?;
                Ok(task)
            }
            Err(error) => Err(self.task_failure_with_recovery(archive_error(error))),
        }
    }

    /// Passes the reviewed name to the atomic repository guard and adopts the stored task.
    /// On failure, refreshes authoritative state without discarding the original error.
    pub fn rename_task_with_expected_name(
        &mut self,
        id: TaskId,
        expected_name: &TaskName,
        name: TaskName,
        occurred_at: DateTime<Utc>,
    ) -> Result<Task, ApplicationError> {
        match self.repository.compare_and_rename_task(
            id,
            expected_name,
            name,
            canonical_timestamp(occurred_at),
        ) {
            Ok(task) => {
                self.replace_task(task.clone());
                Ok(task)
            }
            Err(error) => Err(self.task_failure_with_recovery(error.into())),
        }
    }

    /// Archives under the repository name guard after a tracking preflight.
    /// A failed refresh after commit retains the archived task and reports recovery failure.
    pub fn archive_task_with_expected_name(
        &mut self,
        id: TaskId,
        expected_name: &TaskName,
        occurred_at: DateTime<Utc>,
    ) -> Result<Task, ApplicationError> {
        self.refresh_task_list()?;
        match self.repository.compare_and_archive_task(
            id,
            expected_name,
            canonical_timestamp(occurred_at),
        ) {
            Ok(task) => {
                self.replace_task(task.clone());
                self.refresh_after_task_operation()?;
                Ok(task)
            }
            Err(error) => Err(self.task_failure_with_recovery(archive_error(error))),
        }
    }

    pub fn unarchive_task(
        &mut self,
        id: TaskId,
        occurred_at: DateTime<Utc>,
    ) -> Result<Task, ApplicationError> {
        let occurred_at = canonical_timestamp(occurred_at);
        // Another client may have restored this task and started tracking it
        // since our last load. Refresh before the write so a read failure
        // prevents the unarchive and Idle is never reported over an active
        // worklog that survived the call.
        self.refresh_task_list()?;
        match self.repository.unarchive_task(id, occurred_at) {
            Ok(task) => {
                self.replace_task(task.clone());
                self.refresh_after_task_operation()?;
                Ok(task)
            }
            Err(error) => Err(self.task_failure_with_recovery(error.into())),
        }
    }

    pub fn preview_inactive_tasks(
        &mut self,
        as_of: DateTime<Utc>,
    ) -> Result<Vec<Task>, ApplicationError> {
        self.preview_inactive_tasks_with_period(as_of, InactivityPeriod::default())
    }

    pub fn archive_inactive_tasks(
        &mut self,
        expected_ids: &[TaskId],
        as_of: DateTime<Utc>,
    ) -> Result<Vec<Task>, ApplicationError> {
        self.archive_inactive_tasks_with_period(expected_ids, as_of, InactivityPeriod::default())
    }

    pub fn preview_inactive_tasks_with_period(
        &mut self,
        as_of: DateTime<Utc>,
        period: InactivityPeriod,
    ) -> Result<Vec<Task>, ApplicationError> {
        let preview = self
            .repository
            .preview_inactive_tasks_with_period(canonical_timestamp(as_of), period)?;
        self.adopt_tracking_read(preview.tracking)?;
        for task in &preview.tasks {
            self.replace_task(task.clone());
        }
        Ok(preview.tasks)
    }

    pub fn archive_inactive_tasks_with_period(
        &mut self,
        expected_ids: &[TaskId],
        as_of: DateTime<Utc>,
        period: InactivityPeriod,
    ) -> Result<Vec<Task>, ApplicationError> {
        match self.repository.archive_inactive_tasks_with_period(
            expected_ids,
            canonical_timestamp(as_of),
            period,
        ) {
            Ok(archive) => {
                self.adopt_tracking_read(archive.tracking)?;
                for task in &archive.tasks {
                    self.replace_task(task.clone());
                }
                Ok(archive.tasks)
            }
            Err(error) => Err(self.task_failure_with_recovery(error.into())),
        }
    }

    fn task_failure_with_recovery(&mut self, primary: ApplicationError) -> ApplicationError {
        match self.refresh_after_task_operation() {
            Ok(()) => primary,
            Err(recovery) => primary.with_recovery_failure(recovery),
        }
    }

    /// Creates a task with a caller-owned identifier, which makes remote retries safe.
    pub fn create_task_with_id(
        &mut self,
        id: TaskId,
        name: TaskName,
        occurred_at: DateTime<Utc>,
    ) -> Result<Task, ApplicationError> {
        let occurred_at = canonical_timestamp(occurred_at);
        self.store_new_task(Task::create(id, name, occurred_at))
    }

    fn store_new_task(&mut self, task: Task) -> Result<Task, ApplicationError> {
        self.repository.create_task(task.clone())?;
        self.replace_task(task.clone());
        Ok(task)
    }
}

/// Reports an active task as a tracking rule violation, as the preflight does.
fn archive_error(error: RepositoryError) -> ApplicationError {
    match error {
        RepositoryError::TaskIsActive { id } => TrackingError::TaskIsActive { id }.into(),
        error => error.into(),
    }
}
