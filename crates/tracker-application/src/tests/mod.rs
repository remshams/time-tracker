use std::cell::RefCell;
use std::hash::{Hash, Hasher};
use std::rc::Rc;

use chrono::{DateTime, TimeDelta, Utc};
use tracker_domain::{
    ActiveWorklog, DailyNote, DailyNoteText, InactivityPeriod, NoteDate, Project, ProjectId,
    ProjectName, Task, TaskId, TaskName, TrackingError, TrackingState, Worklog,
    WorklogCorrectionError, WorklogId, WorklogTimes,
};

use super::*;

#[derive(Default)]
struct Data {
    tasks: Vec<TaskListItem>,
    worklogs: Vec<Worklog>,
    fail_next_write: Option<RepositoryError>,
    fail_reads: bool,
    replacement_on_failure: Option<Worklog>,
    fail_reads_after_write: bool,
    fail_reads_after_task_write: bool,
    hide_next_active_read: bool,
    list_reads: usize,
    move_writes: usize,
    split_writes: usize,
    deletion_writes: usize,
    inactive_preview_request: Option<(DateTime<Utc>, InactivityPeriod)>,
    inactive_archive_request: Option<(DateTime<Utc>, InactivityPeriod)>,
    history_revisions: Vec<(TaskId, i64)>,
    daily_notes: Vec<(DailyNote, DateTime<Utc>)>,
    projects: Vec<Project>,
}

#[derive(Clone, Default)]
struct MemoryRepository(Rc<RefCell<Data>>);

impl MemoryRepository {
    fn inactive_tasks(
        data: &Data,
        as_of: DateTime<Utc>,
        period: InactivityPeriod,
    ) -> Result<Vec<Task>, RepositoryError> {
        let cutoff = as_of
            .checked_sub_signed(TimeDelta::days(i64::from(period.days())))
            .ok_or_else(|| RepositoryError::Constraint {
                message: "inactive task cutoff is outside the supported timestamp range".to_owned(),
            })?;
        Ok(data
            .tasks
            .iter()
            .filter(|item| {
                let task = &item.task;
                !task.is_archived()
                    && task.created_at() < cutoff
                    && task.updated_at() < cutoff
                    && !data.worklogs.iter().any(|worklog| {
                        worklog.task_id() == task.id()
                            && (worklog.is_active()
                                || worklog
                                    .end()
                                    .is_some_and(|end| end > cutoff && end > worklog.start()))
                    })
            })
            .map(|item| item.task.clone())
            .collect())
    }

    fn ensure_project_takes_tasks(data: &Data, id: ProjectId) -> Result<(), RepositoryError> {
        match data.projects.iter().find(|project| project.id() == id) {
            None => Err(RepositoryError::ProjectNotFound { id }),
            Some(project) if project.takes_tasks() => Ok(()),
            Some(_) => Err(RepositoryError::ProjectArchived { id }),
        }
    }

    fn global_revision(data: &Data) -> i64 {
        let mut rows = data.worklogs.iter().collect::<Vec<_>>();
        rows.sort_by_key(|worklog| worklog.id());
        let mut digest = std::collections::hash_map::DefaultHasher::new();
        for worklog in rows {
            worklog.id().hash(&mut digest);
            worklog.task_id().hash(&mut digest);
            worklog.start().hash(&mut digest);
            worklog.end().hash(&mut digest);
        }
        digest.finish() as i64
    }

    fn with_tasks(tasks: Vec<Task>) -> Self {
        let items = tasks
            .into_iter()
            .map(|task| TaskListItem {
                task,
                latest_work_start: None,
            })
            .collect::<Vec<_>>();
        Self(Rc::new(RefCell::new(Data {
            tasks: items,
            ..Data::default()
        })))
    }

    fn fail_next_write(&self, error: RepositoryError, replacement: Option<Worklog>) {
        let mut data = self.0.borrow_mut();
        data.fail_next_write = Some(error);
        data.replacement_on_failure = replacement;
    }

    fn fail_recovery_after_next_write(&self) {
        self.0.borrow_mut().fail_reads_after_write = true;
    }

    fn fail_refresh_after_next_task_write(&self) {
        self.0.borrow_mut().fail_reads_after_task_write = true;
    }

    fn hide_next_active_read(&self) {
        self.0.borrow_mut().hide_next_active_read = true;
    }

    fn read_guard(&self) -> Result<(), RepositoryError> {
        if self.0.borrow().fail_reads {
            Err(RepositoryError::Backend {
                message: "read failed".to_owned(),
            })
        } else {
            Ok(())
        }
    }

    fn task_items(data: &Data) -> Vec<TaskListItem> {
        let mut task_items = data.tasks.clone();
        for item in &mut task_items {
            item.latest_work_start = data
                .worklogs
                .iter()
                .filter(|worklog| worklog.task_id() == item.task.id())
                .map(Worklog::start)
                .max();
        }
        task_items
    }

    fn tracking_read(data: &Data) -> ActiveTrackingRead {
        let active_worklog = data
            .worklogs
            .iter()
            .find(|worklog| worklog.is_active())
            .cloned();
        let active_task_item = active_worklog.as_ref().and_then(|active| {
            Self::task_items(data)
                .into_iter()
                .find(|item| item.task.id() == active.task_id())
        });
        ActiveTrackingRead {
            active_worklog,
            active_task_item,
        }
    }

    fn revision(data: &Data, task_id: TaskId) -> i64 {
        data.history_revisions
            .iter()
            .find(|(id, _)| *id == task_id)
            .map_or(0, |(_, revision)| *revision)
    }

    fn bump_revision(data: &mut Data, task_id: TaskId) {
        if let Some((_, revision)) = data
            .history_revisions
            .iter_mut()
            .find(|(id, _)| *id == task_id)
        {
            *revision += 1;
        } else {
            data.history_revisions.push((task_id, 1));
        }
    }

    fn take_write_failure(&self) -> Option<RepositoryError> {
        let mut data = self.0.borrow_mut();
        let error = data.fail_next_write.take()?;
        if let Some(replacement) = data.replacement_on_failure.take() {
            data.worklogs.retain(|worklog| !worklog.is_active());
            data.worklogs.push(replacement);
        }
        if data.fail_reads_after_write {
            data.fail_reads = true;
            data.fail_reads_after_write = false;
        }
        Some(error)
    }

    fn active_worklog(&self) -> Result<Option<Worklog>, RepositoryError> {
        self.read_guard()?;
        let mut data = self.0.borrow_mut();
        if data.hide_next_active_read {
            data.hide_next_active_read = false;
            return Ok(None);
        }
        Ok(data
            .worklogs
            .iter()
            .find(|worklog| worklog.is_active())
            .cloned())
    }
}

impl TrackerRepository for MemoryRepository {
    fn load_task_item(&self, id: TaskId) -> Result<Option<TaskListItem>, RepositoryError> {
        self.read_guard()?;
        Ok(Self::task_items(&self.0.borrow())
            .into_iter()
            .find(|item| item.task.id() == id))
    }

    fn load_task_catalog(&self) -> Result<Vec<TaskListItem>, RepositoryError> {
        self.read_guard()?;
        Ok(Self::task_items(&self.0.borrow()))
    }

    fn create_task(&self, task: Task) -> Result<(), RepositoryError> {
        if let Some(error) = self.take_write_failure() {
            return Err(error);
        }
        let mut data = self.0.borrow_mut();
        if data.tasks.iter().any(|item| item.task.id() == task.id()) {
            return Err(RepositoryError::TaskAlreadyExists { id: task.id() });
        }
        if let Some(project_id) = task.project_id() {
            Self::ensure_project_takes_tasks(&data, project_id)?;
        }
        data.tasks.push(TaskListItem {
            task,
            latest_work_start: None,
        });
        data.tasks.sort_by_key(|a| a.task.id());
        Ok(())
    }

    /// Models the reviewed-project check and the target project rule.
    fn compare_and_move_task_to_project(
        &self,
        id: TaskId,
        expected_project_id: Option<ProjectId>,
        project_id: Option<ProjectId>,
        occurred_at: DateTime<Utc>,
    ) -> Result<Task, RepositoryError> {
        if let Some(error) = self.take_write_failure() {
            return Err(error);
        }
        let mut data = self.0.borrow_mut();
        let index = data
            .tasks
            .iter()
            .position(|item| item.task.id() == id)
            .ok_or(RepositoryError::TaskNotFound { id })?;
        let current = data.tasks[index].task.project_id();
        if current != expected_project_id {
            return Err(RepositoryError::TaskChanged { id });
        }
        if let Some(target) = project_id.filter(|_| project_id != current) {
            Self::ensure_project_takes_tasks(&data, target)?;
        }
        let task = &mut data.tasks[index].task;
        task.move_to_project(project_id, occurred_at);
        Ok(task.clone())
    }

    fn load_task_tracking_resources(
        &self,
    ) -> Result<(Vec<TaskListItem>, Option<Worklog>), RepositoryError> {
        self.read_guard()?;
        let data = self.0.borrow();
        Ok((
            Self::task_items(&data),
            Self::tracking_read(&data).active_worklog,
        ))
    }

    fn rename_task(
        &self,
        id: TaskId,
        name: TaskName,
        occurred_at: DateTime<Utc>,
    ) -> Result<Task, RepositoryError> {
        if let Some(error) = self.take_write_failure() {
            return Err(error);
        }
        let mut data = self.0.borrow_mut();
        let index = data
            .tasks
            .iter()
            .position(|item| item.task.id() == id)
            .ok_or(RepositoryError::TaskNotFound { id })?;
        // The domain method carries the semantics the storage statement
        // implements: an equal name changes nothing, and a real rename
        // never moves `updated_at` backward.
        data.tasks[index].task.rename(name, occurred_at);
        Ok(data.tasks[index].task.clone())
    }

    fn archive_task(
        &self,
        id: TaskId,
        occurred_at: DateTime<Utc>,
    ) -> Result<Task, RepositoryError> {
        if let Some(error) = self.take_write_failure() {
            return Err(error);
        }
        let mut data = self.0.borrow_mut();
        let index = data
            .tasks
            .iter()
            .position(|item| item.task.id() == id)
            .ok_or(RepositoryError::TaskNotFound { id })?;
        // The archive trigger's rule: a running task cannot archive. An
        // already archived task cannot run, so the idempotent case
        // passes.
        if !data.tasks[index].task.is_archived()
            && data
                .worklogs
                .iter()
                .any(|worklog| worklog.task_id() == id && worklog.is_active())
        {
            return Err(RepositoryError::TaskIsActive { id });
        }
        data.tasks[index].task.archive(occurred_at);
        let task = data.tasks[index].task.clone();
        if data.fail_reads_after_task_write {
            data.fail_reads = true;
            data.fail_reads_after_task_write = false;
        }
        Ok(task)
    }

    /// Models the repository name guard in the single-threaded fixture before applying a rename.
    fn compare_and_rename_task(
        &self,
        id: TaskId,
        expected_name: &TaskName,
        name: TaskName,
        occurred_at: DateTime<Utc>,
    ) -> Result<Task, RepositoryError> {
        let data = self.0.borrow();
        let task = data
            .tasks
            .iter()
            .find(|item| item.task.id() == id)
            .ok_or(RepositoryError::TaskNotFound { id })?;
        if task.task.name() != expected_name {
            return Err(RepositoryError::TaskChanged { id });
        }
        drop(data);
        self.rename_task(id, name, occurred_at)
    }

    /// Models the reviewed-name check before applying active-task protection and archive failure injection.
    fn compare_and_archive_task(
        &self,
        id: TaskId,
        expected_name: &TaskName,
        occurred_at: DateTime<Utc>,
    ) -> Result<Task, RepositoryError> {
        let data = self.0.borrow();
        let task = data
            .tasks
            .iter()
            .find(|item| item.task.id() == id)
            .ok_or(RepositoryError::TaskNotFound { id })?;
        if task.task.name() != expected_name {
            return Err(RepositoryError::TaskChanged { id });
        }
        drop(data);
        self.archive_task(id, occurred_at)
    }

    /// Restores fixture metadata and can inject a post-commit read failure to exercise recovery.
    fn unarchive_task(
        &self,
        id: TaskId,
        occurred_at: DateTime<Utc>,
    ) -> Result<Task, RepositoryError> {
        if let Some(error) = self.take_write_failure() {
            return Err(error);
        }
        let mut data = self.0.borrow_mut();
        let index = data
            .tasks
            .iter()
            .position(|item| item.task.id() == id)
            .ok_or(RepositoryError::TaskNotFound { id })?;
        data.tasks[index].task.restore(occurred_at);
        let task = data.tasks[index].task.clone();
        if data.fail_reads_after_task_write {
            data.fail_reads = true;
            data.fail_reads_after_task_write = false;
        }
        Ok(task)
    }

    fn preview_inactive_tasks_with_period(
        &self,
        as_of: DateTime<Utc>,
        period: InactivityPeriod,
    ) -> Result<InactiveTaskPreviewRead, RepositoryError> {
        self.read_guard()?;
        self.0.borrow_mut().inactive_preview_request = Some((as_of, period));
        let data = self.0.borrow();
        Ok(InactiveTaskPreviewRead {
            tasks: Self::inactive_tasks(&data, as_of, period)?,
            tracking: Self::tracking_read(&data),
        })
    }

    fn archive_inactive_tasks_with_period(
        &self,
        expected_ids: &[TaskId],
        as_of: DateTime<Utc>,
        period: InactivityPeriod,
    ) -> Result<InactiveTaskArchive, RepositoryError> {
        if let Some(error) = self.take_write_failure() {
            return Err(error);
        }
        let mut data = self.0.borrow_mut();
        data.inactive_archive_request = Some((as_of, period));
        let mut tasks = Self::inactive_tasks(&data, as_of, period)?;
        if tasks.iter().map(Task::id).collect::<Vec<_>>() != expected_ids {
            return Err(RepositoryError::InactiveTaskCandidatesChanged);
        }
        for task in &mut tasks {
            task.archive(as_of);
            data.tasks
                .iter_mut()
                .find(|item| item.task.id() == task.id())
                .unwrap()
                .task = task.clone();
        }
        Ok(InactiveTaskArchive {
            tasks,
            tracking: Self::tracking_read(&data),
        })
    }

    fn task_list_report_read(
        &self,
        start: DateTime<Utc>,
        end: DateTime<Utc>,
        now: DateTime<Utc>,
    ) -> Result<TaskListReportRead, RepositoryError> {
        let data = self.0.borrow();
        let read = self.report_read(start, end, now)?;
        Ok(TaskListReportRead {
            items: Self::task_items(&data),
            rows: read.rows,
            active_worklog: read.tracking.active_worklog,
        })
    }

    fn report_read(
        &self,
        start: DateTime<Utc>,
        end: DateTime<Utc>,
        now: DateTime<Utc>,
    ) -> Result<ReportRead, RepositoryError> {
        self.read_guard()?;
        let data = self.0.borrow();
        let mut rows = Vec::new();
        for item in &data.tasks {
            let duration = data
                .worklogs
                .iter()
                .filter(|worklog| worklog.task_id() == item.task.id())
                .map(|worklog| {
                    let clipped_start = worklog.start().max(start);
                    let clipped_end = worklog.end().unwrap_or(now).min(end);
                    (clipped_end - clipped_start).max(chrono::TimeDelta::zero())
                })
                .sum::<chrono::TimeDelta>();
            if duration > chrono::TimeDelta::zero() {
                rows.push(ReportRow {
                    task: item.task.clone(),
                    duration,
                });
            }
        }
        Ok(ReportRead {
            rows,
            tracking: Self::tracking_read(&data),
        })
    }

    fn worklogs_in_range(
        &self,
        from: DateTime<Utc>,
        to: DateTime<Utc>,
    ) -> Result<Vec<TaskWorklog>, RepositoryError> {
        self.read_guard()?;
        let data = self.0.borrow();
        let mut worklogs = data
            .worklogs
            .iter()
            .filter(|worklog| {
                from < to && worklog.start() < to && worklog.end().is_none_or(|end| end > from)
            })
            .filter_map(|worklog| {
                let item = data
                    .tasks
                    .iter()
                    .find(|item| item.task.id() == worklog.task_id())?;
                Some(TaskWorklog {
                    task: item.task.clone(),
                    worklog: worklog.clone(),
                })
            })
            .collect::<Vec<_>>();
        worklogs.sort_by_key(|row| (row.worklog.start(), row.worklog.id()));
        Ok(worklogs)
    }

    fn global_worklog_page(
        &self,
        after: Option<&GlobalWorklogCursor>,
    ) -> Result<GlobalWorklogPage, RepositoryError> {
        self.read_guard()?;
        let data = self.0.borrow();
        let revision = Self::global_revision(&data);
        if after.is_some_and(|cursor| cursor.revision != revision) {
            return Err(RepositoryError::GlobalWorklogHistoryChanged);
        }
        let mut worklogs = data.worklogs.clone();
        worklogs.sort_by_key(|worklog| (std::cmp::Reverse(worklog.start()), worklog.id()));
        let first = match after {
            None => 0,
            Some(cursor) => worklogs
                .iter()
                .position(|worklog| worklog.id() == cursor.id)
                .map(|index| index + 1)
                .ok_or(RepositoryError::GlobalWorklogHistoryChanged)?,
        };
        let mut worklogs = worklogs
            .into_iter()
            .skip(first)
            .take(WORKLOG_PAGE_SIZE + 1)
            .collect::<Vec<_>>();
        let has_next = worklogs.len() > WORKLOG_PAGE_SIZE;
        worklogs.truncate(WORKLOG_PAGE_SIZE);
        let next_cursor = has_next.then(|| {
            let last = worklogs.last().expect("a full page has a last worklog");
            GlobalWorklogCursor {
                id: last.id(),
                revision,
            }
        });
        let task_items = Self::task_items(&data)
            .into_iter()
            .filter(|item| {
                worklogs
                    .iter()
                    .any(|worklog| worklog.task_id() == item.task.id())
            })
            .collect();
        Ok(GlobalWorklogPage {
            worklogs,
            task_items,
            tracking: Some(Self::tracking_read(&data)),
            next_cursor,
        })
    }

    fn find_worklog(&self, id: WorklogId) -> Result<Option<Worklog>, RepositoryError> {
        self.read_guard()?;
        Ok(self
            .0
            .borrow()
            .worklogs
            .iter()
            .find(|worklog| worklog.id() == id)
            .cloned())
    }

    fn compare_and_move_worklog(
        &self,
        id: WorklogId,
        expected_source_task_id: TaskId,
        expected: WorklogTimes,
        destination_task_id: TaskId,
    ) -> Result<WorklogMove, RepositoryError> {
        self.0.borrow_mut().move_writes += 1;
        if let Some(error) = self.take_write_failure() {
            return Err(error);
        }
        let mut data = self.0.borrow_mut();
        let index = data
            .worklogs
            .iter()
            .position(|worklog| worklog.id() == id)
            .ok_or(RepositoryError::WorklogNotFound { id })?;
        let stored = data.worklogs[index].clone();
        if stored.task_id() != expected_source_task_id || stored.times() != expected {
            return Err(RepositoryError::WorklogChanged { id });
        }
        if destination_task_id == expected_source_task_id {
            return Err(RepositoryError::Constraint {
                message: "a worklog must move to a different task".to_owned(),
            });
        }
        let destination = data
            .tasks
            .iter()
            .find(|item| item.task.id() == destination_task_id)
            .ok_or(RepositoryError::TaskNotFound {
                id: destination_task_id,
            })?;
        if destination.task.is_archived() {
            return Err(RepositoryError::TaskArchived {
                id: destination_task_id,
            });
        }
        let moved =
            stored
                .moved_to(destination_task_id)
                .map_err(|error| RepositoryError::Constraint {
                    message: error.to_string(),
                })?;
        if has_same_task_overlap(&data.worklogs, &moved, Some(id)) {
            return Err(RepositoryError::SameTaskWorklogOverlap { id });
        }
        data.worklogs[index] = moved.clone();
        Self::bump_revision(&mut data, expected_source_task_id);
        Self::bump_revision(&mut data, destination_task_id);
        let source_task_latest_work_start = data
            .worklogs
            .iter()
            .filter(|worklog| worklog.task_id() == expected_source_task_id)
            .map(Worklog::start)
            .max();
        let destination_task_latest_work_start = data
            .worklogs
            .iter()
            .filter(|worklog| worklog.task_id() == destination_task_id)
            .map(Worklog::start)
            .max();
        let active_worklog = data
            .worklogs
            .iter()
            .find(|worklog| worklog.is_active())
            .cloned();
        let active_task_latest_work_start = match active_worklog.as_ref() {
            Some(active) if active.task_id() == expected_source_task_id => {
                source_task_latest_work_start
            }
            Some(active) if active.task_id() == destination_task_id => {
                destination_task_latest_work_start
            }
            Some(active) => data
                .worklogs
                .iter()
                .filter(|worklog| worklog.task_id() == active.task_id())
                .map(Worklog::start)
                .max(),
            None => None,
        };
        Ok(WorklogMove {
            worklog: moved,
            source_task_latest_work_start,
            destination_task_latest_work_start,
            active_worklog,
            active_task_latest_work_start,
        })
    }

    fn compare_and_split_worklog(
        &self,
        expected_task_id: TaskId,
        expected: WorklogTimes,
        earlier: &Worklog,
        later: &Worklog,
    ) -> Result<WorklogSplit, RepositoryError> {
        self.0.borrow_mut().split_writes += 1;
        let id = earlier.id();
        if let Some(error) = self.take_write_failure() {
            return Err(error);
        }
        let mut data = self.0.borrow_mut();
        let index = data
            .worklogs
            .iter()
            .position(|worklog| worklog.id() == id)
            .ok_or(RepositoryError::WorklogNotFound { id })?;
        let stored = &data.worklogs[index];
        if stored.task_id() != expected_task_id || stored.times() != expected {
            return Err(RepositoryError::WorklogChanged { id });
        }
        for half in [earlier, later] {
            let task = data
                .tasks
                .iter()
                .find(|item| item.task.id() == half.task_id())
                .ok_or(RepositoryError::TaskNotFound { id: half.task_id() })?;
            if task.task.is_archived() {
                return Err(RepositoryError::TaskArchived { id: half.task_id() });
            }
        }
        if data
            .worklogs
            .iter()
            .any(|worklog| worklog.id() == later.id())
        {
            return Err(RepositoryError::WorklogAlreadyExists { id: later.id() });
        }
        for half in [earlier, later] {
            if has_same_task_overlap(&data.worklogs, half, Some(id)) {
                return Err(RepositoryError::SameTaskWorklogOverlap { id: half.id() });
            }
        }
        data.worklogs[index] = earlier.clone();
        data.worklogs.push(later.clone());
        for task_id in [expected_task_id, earlier.task_id(), later.task_id()] {
            Self::bump_revision(&mut data, task_id);
        }
        let latest = |task_id: TaskId| {
            data.worklogs
                .iter()
                .filter(|worklog| worklog.task_id() == task_id)
                .map(Worklog::start)
                .max()
        };
        let active_worklog = data
            .worklogs
            .iter()
            .find(|worklog| worklog.is_active())
            .cloned();
        Ok(WorklogSplit {
            earlier_task_latest_work_start: latest(earlier.task_id()),
            later_task_latest_work_start: latest(later.task_id()),
            active_task_latest_work_start: active_worklog
                .as_ref()
                .and_then(|active| latest(active.task_id())),
            active_worklog,
        })
    }

    fn compare_and_set_worklog_times(
        &self,
        id: WorklogId,
        expected: WorklogTimes,
        replacement: WorklogTimes,
    ) -> Result<WorklogCorrection, RepositoryError> {
        if let Some(error) = self.take_write_failure() {
            return Err(error);
        }
        let mut data = self.0.borrow_mut();
        let index = data
            .worklogs
            .iter()
            .position(|worklog| worklog.id() == id)
            .ok_or(RepositoryError::WorklogNotFound { id })?;
        let stored = &data.worklogs[index];
        let stored_start = stored.start();
        if stored.times() != expected {
            return Err(RepositoryError::WorklogChanged { id });
        }
        if stored.is_active() != replacement.is_active() {
            return Err(RepositoryError::Constraint {
                message: "a correction must preserve active state".to_owned(),
            });
        }
        let corrected = Worklog::new(
            stored.id(),
            stored.task_id(),
            replacement.start(),
            replacement.end(),
        )
        .map_err(|error| RepositoryError::Constraint {
            message: error.to_string(),
        })?;
        if has_same_task_overlap(&data.worklogs, &corrected, Some(id)) {
            return Err(RepositoryError::SameTaskWorklogOverlap { id });
        }
        if corrected.start() != stored_start {
            Self::bump_revision(&mut data, corrected.task_id());
        }
        data.worklogs[index] = corrected.clone();
        let task_latest_work_start = data
            .worklogs
            .iter()
            .filter(|worklog| worklog.task_id() == corrected.task_id())
            .map(Worklog::start)
            .max();
        let active_worklog = data
            .worklogs
            .iter()
            .find(|worklog| worklog.is_active())
            .cloned();
        let active_task_latest_work_start = match active_worklog.as_ref() {
            Some(active) if active.task_id() == corrected.task_id() => task_latest_work_start,
            Some(active) => data
                .worklogs
                .iter()
                .filter(|worklog| worklog.task_id() == active.task_id())
                .map(Worklog::start)
                .max(),
            None => None,
        };
        Ok(WorklogCorrection {
            worklog: corrected,
            task_latest_work_start,
            active_worklog,
            active_task_latest_work_start,
        })
    }

    fn compare_and_delete_completed_worklog(
        &self,
        id: WorklogId,
        expected_task_id: TaskId,
        expected: WorklogTimes,
    ) -> Result<WorklogDeletion, RepositoryError> {
        self.0.borrow_mut().deletion_writes += 1;
        if let Some(error) = self.take_write_failure() {
            return Err(error);
        }
        let mut data = self.0.borrow_mut();
        let index = data
            .worklogs
            .iter()
            .position(|worklog| worklog.id() == id)
            .ok_or(RepositoryError::WorklogNotFound { id })?;
        let stored = &data.worklogs[index];
        if stored.is_active() {
            return Err(RepositoryError::WorklogIsActive { id });
        }
        if stored.task_id() != expected_task_id || stored.times() != expected {
            return Err(RepositoryError::WorklogChanged { id });
        }
        let worklog = data.worklogs.remove(index);
        let task_latest_work_start = data
            .worklogs
            .iter()
            .filter(|candidate| candidate.task_id() == worklog.task_id())
            .map(Worklog::start)
            .max();
        Ok(WorklogDeletion {
            worklog,
            task_latest_work_start,
        })
    }

    fn worklog_page(
        &self,
        task_id: TaskId,
        after: Option<&WorklogCursor>,
    ) -> Result<WorklogPage, RepositoryError> {
        self.read_guard()?;
        let data = self.0.borrow();
        let revision = Self::revision(&data, task_id);
        if after.is_some_and(|cursor| cursor.revision != revision) {
            return Err(RepositoryError::WorklogHistoryChanged { task_id });
        }
        let active_worklog = data
            .worklogs
            .iter()
            .find(|worklog| worklog.is_active())
            .cloned();
        let requested_task_latest_work_start = data
            .worklogs
            .iter()
            .filter(|worklog| worklog.task_id() == task_id)
            .map(Worklog::start)
            .max();
        let active_task_latest_work_start = active_worklog.as_ref().and_then(|active| {
            if active.task_id() == task_id {
                requested_task_latest_work_start
            } else {
                data.worklogs
                    .iter()
                    .filter(|worklog| worklog.task_id() == active.task_id())
                    .map(Worklog::start)
                    .max()
            }
        });
        let mut worklogs = data
            .worklogs
            .iter()
            .filter(|worklog| worklog.task_id() == task_id)
            .cloned()
            .collect::<Vec<_>>();
        // History order: start descending, then identifier ascending.
        worklogs.sort_by_key(|worklog| (std::cmp::Reverse(worklog.start()), worklog.id()));
        let first = match after {
            None => 0,
            Some(cursor) => worklogs
                .iter()
                .position(|worklog| worklog.id() == cursor.id)
                .map(|index| index + 1)
                .ok_or(RepositoryError::WorklogHistoryChanged { task_id })?,
        };
        // One worklog past the page size reveals whether a next page
        // follows; the extra worklog is dropped again before returning.
        let overshot = worklogs
            .into_iter()
            .skip(first)
            .take(WORKLOG_PAGE_SIZE + 1)
            .collect::<Vec<_>>();
        let has_next = overshot.len() > WORKLOG_PAGE_SIZE;
        let worklogs = overshot
            .into_iter()
            .take(WORKLOG_PAGE_SIZE)
            .collect::<Vec<_>>();
        let next_cursor = has_next.then(|| {
            let last = worklogs.last().expect("a full page has a last worklog");
            WorklogCursor {
                id: last.id(),
                revision,
            }
        });
        Ok(WorklogPage {
            worklogs,
            adoption: Some(WorklogPageAdoption {
                requested_task_latest_work_start,
                active_worklog,
                active_task_latest_work_start,
            }),
            next_cursor,
        })
    }

    fn active_worklog(&self) -> Result<Option<Worklog>, RepositoryError> {
        MemoryRepository::active_worklog(self)
    }

    fn insert_worklog(&self, worklog: &Worklog) -> Result<(), RepositoryError> {
        if let Some(error) = self.take_write_failure() {
            return Err(error);
        }
        let mut data = self.0.borrow_mut();
        let task = data
            .tasks
            .iter()
            .find(|item| item.task.id() == worklog.task_id())
            .ok_or(RepositoryError::TaskNotFound {
                id: worklog.task_id(),
            })?;
        if task.task.is_archived() {
            return Err(RepositoryError::TaskArchived {
                id: worklog.task_id(),
            });
        }
        if data
            .worklogs
            .iter()
            .any(|stored| stored.id() == worklog.id())
        {
            return Err(RepositoryError::WorklogAlreadyExists { id: worklog.id() });
        }
        if worklog.is_active() && data.worklogs.iter().any(Worklog::is_active) {
            return Err(RepositoryError::ActiveWorklogExists);
        }
        if has_same_task_overlap(&data.worklogs, worklog, None) {
            return Err(RepositoryError::SameTaskWorklogOverlap { id: worklog.id() });
        }
        data.worklogs.push(worklog.clone());
        Ok(())
    }

    fn stop_worklog(
        &self,
        id: WorklogId,
        expected_start: DateTime<Utc>,
        end: DateTime<Utc>,
    ) -> Result<Worklog, RepositoryError> {
        if let Some(error) = self.take_write_failure() {
            return Err(error);
        }
        let mut data = self.0.borrow_mut();
        let index = data
            .worklogs
            .iter()
            .position(|worklog| worklog.id() == id)
            .ok_or(RepositoryError::WorklogNotFound { id })?;
        let stored = &data.worklogs[index];
        if !stored.is_active() {
            return Err(RepositoryError::WorklogAlreadyStopped { id });
        }
        if stored.start() != expected_start {
            return Err(RepositoryError::WorklogChanged { id });
        }
        let stopped = Worklog::new(stored.id(), stored.task_id(), stored.start(), Some(end))
            .map_err(|error| RepositoryError::Constraint {
                message: error.to_string(),
            })?;
        if has_same_task_overlap(&data.worklogs, &stopped, Some(id)) {
            return Err(RepositoryError::SameTaskWorklogOverlap { id });
        }
        data.worklogs[index] = stopped.clone();
        Ok(stopped)
    }

    fn switch_worklog(
        &self,
        id: WorklogId,
        expected_start: DateTime<Utc>,
        stop_at: DateTime<Utc>,
        next: &Worklog,
    ) -> Result<(), RepositoryError> {
        if let Some(error) = self.take_write_failure() {
            return Err(error);
        }
        let mut data = self.0.borrow_mut();
        let Some(index) = data.worklogs.iter().position(|worklog| worklog.id() == id) else {
            return Err(RepositoryError::WorklogNotFound { id });
        };
        if !data.worklogs[index].is_active() {
            return Err(RepositoryError::WorklogAlreadyStopped { id });
        }
        if data.worklogs[index].start() != expected_start {
            return Err(RepositoryError::WorklogChanged { id });
        }
        if !next.is_active() {
            return Err(RepositoryError::Constraint {
                message: "a switch replacement must be active".to_owned(),
            });
        }
        let task = data
            .tasks
            .iter()
            .find(|item| item.task.id() == next.task_id())
            .ok_or(RepositoryError::TaskNotFound { id: next.task_id() })?;
        if task.task.is_archived() {
            return Err(RepositoryError::TaskArchived { id: next.task_id() });
        }
        if data
            .worklogs
            .iter()
            .any(|worklog| worklog.id() == next.id())
        {
            return Err(RepositoryError::WorklogAlreadyExists { id: next.id() });
        }

        let active = &data.worklogs[index];
        let stopped = Worklog::new(active.id(), active.task_id(), active.start(), Some(stop_at))
            .map_err(|error| RepositoryError::Constraint {
                message: error.to_string(),
            })?;
        let mut staged = data.worklogs.clone();
        staged[index] = stopped;
        if has_same_task_overlap(&staged, next, None) {
            return Err(RepositoryError::SameTaskWorklogOverlap { id: next.id() });
        }
        staged.push(next.clone());
        data.worklogs = staged;
        Ok(())
    }

    fn daily_notes(&self, date: NoteDate) -> Result<Vec<DailyNote>, RepositoryError> {
        self.read_guard()?;
        let mut notes: Vec<DailyNote> = self
            .0
            .borrow()
            .daily_notes
            .iter()
            .map(|(note, _)| note)
            .filter(|note| note.date() == date)
            .cloned()
            .collect();
        notes.sort_by_key(DailyNote::task_id);
        Ok(notes)
    }

    /// Models the reviewed-text check, the task check and write failure injection.
    fn compare_and_set_daily_note(
        &self,
        task_id: TaskId,
        date: NoteDate,
        expected: Option<&DailyNoteText>,
        text: Option<&DailyNoteText>,
        occurred_at: DateTime<Utc>,
    ) -> Result<Option<DailyNote>, RepositoryError> {
        if let Some(error) = self.take_write_failure() {
            return Err(error);
        }
        let mut data = self.0.borrow_mut();
        if !data.tasks.iter().any(|item| item.task.id() == task_id) {
            return Err(RepositoryError::TaskNotFound { id: task_id });
        }
        let position = data
            .daily_notes
            .iter()
            .position(|(note, _)| note.task_id() == task_id && note.date() == date);
        let stored = position.map(|index| data.daily_notes[index].0.text().clone());
        if stored.as_ref() != expected {
            return Err(RepositoryError::DailyNoteChanged { task_id, date });
        }
        if stored.as_ref() == text {
            return Ok(position.map(|index| data.daily_notes[index].0.clone()));
        }
        if let Some(index) = position {
            data.daily_notes.remove(index);
        }
        let note = text.map(|text| DailyNote::new(task_id, date, text.clone()));
        if let Some(note) = &note {
            data.daily_notes.push((note.clone(), occurred_at));
        }
        Ok(note)
    }

    fn projects(&self) -> Result<Vec<Project>, RepositoryError> {
        self.read_guard()?;
        Ok(self.0.borrow().projects.clone())
    }

    /// Stores the project as is; the storage tests cover the name rule.
    fn create_project(&self, project: &Project) -> Result<(), RepositoryError> {
        if let Some(error) = self.take_write_failure() {
            return Err(error);
        }
        self.0.borrow_mut().projects.push(project.clone());
        Ok(())
    }

    /// Models the reviewed-name check; the storage tests cover the name rule.
    fn compare_and_rename_project(
        &self,
        id: ProjectId,
        expected_name: &ProjectName,
        name: ProjectName,
        occurred_at: DateTime<Utc>,
    ) -> Result<Project, RepositoryError> {
        let mut data = self.0.borrow_mut();
        let project = data
            .projects
            .iter_mut()
            .find(|project| project.id() == id)
            .ok_or(RepositoryError::ProjectNotFound { id })?;
        if project.name() != expected_name {
            return Err(RepositoryError::ProjectChanged { id });
        }
        project.rename(name, occurred_at);
        Ok(project.clone())
    }
}

fn has_same_task_overlap(
    worklogs: &[Worklog],
    candidate: &Worklog,
    excluded: Option<WorklogId>,
) -> bool {
    worklogs
        .iter()
        .any(|stored| Some(stored.id()) != excluded && stored.overlaps(candidate))
}

fn at(seconds: i64) -> DateTime<Utc> {
    DateTime::from_timestamp(seconds, 0).unwrap()
}

fn at_nanos(seconds: i64, nanos: u32) -> DateTime<Utc> {
    DateTime::from_timestamp(seconds, nanos).unwrap()
}

fn task(tag: u128, name: &str) -> Task {
    Task::create(
        TaskId::from_uuid(uuid::Uuid::from_u128(tag)),
        TaskName::new(name).unwrap(),
        at(100),
    )
}

fn stamped_task(tag: u128, name: &str, created: i64, updated: i64) -> Task {
    Task::rehydrate(
        TaskId::from_uuid(uuid::Uuid::from_u128(tag)),
        TaskName::new(name).unwrap(),
        false,
        None,
        at(created),
        at(updated),
    )
    .unwrap()
}

fn worklog(tag: u128, task_id: TaskId, start: i64) -> Worklog {
    Worklog::begin(
        WorklogId::from_uuid(uuid::Uuid::from_u128(tag)),
        task_id,
        at(start),
    )
}

fn completed_worklog(tag: u128, task_id: TaskId, start: i64, end: i64) -> Worklog {
    Worklog::new(
        WorklogId::from_uuid(uuid::Uuid::from_u128(tag)),
        task_id,
        at(start),
        Some(at(end)),
    )
    .unwrap()
}

fn ordered_names(
    application: &TrackerApplication<MemoryRepository>,
    ordering: TaskOrdering,
) -> Vec<String> {
    application
        .tasks(ordering)
        .into_iter()
        .map(|item| item.task.name().to_string())
        .collect()
}

mod daily_notes;
mod error;
mod model;
mod projects;
mod reports;
mod service;
mod splits;
mod tasks;
mod tracking;
mod worklogs;
