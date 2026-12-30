//! Worklog history queries and commands.

use jiff::Timestamp;
use tracker_domain::{Project, TaskId, Worklog, WorklogId, WorklogSplitMove, WorklogTimes};

use super::{TrackerApplication, canonical_timestamp, canonical_worklog_times};
use crate::task_search::{matches_through_project, search_tasks};
use crate::timestamps::canonical_worklog;
use crate::worklog_correction::check_worklog_correction;
use crate::{
    ApplicationError, GlobalWorklogCursor, GlobalWorklogPage, MoveCandidate, RepositoryError,
    SearchedProject, TaskListItem, TaskOrdering, TaskWorklog, TrackerRepository, WorklogCursor,
    WorklogPage,
};

/// Selects the non-archived tasks in `searched` that match the query. Tasks
/// whose names match come first, in search order. Without a picked project,
/// tasks that match through the name of their project follow by recent activity.
/// An empty query selects every non-archived task in `searched`.
pub fn search_active_tasks_in(
    items: &[TaskListItem],
    projects: &[Project],
    query: &str,
    searched: SearchedProject,
) -> Vec<TaskId> {
    let found = match searched {
        SearchedProject::Any => active_matches_with_projects(items, projects, query),
        SearchedProject::Only(picked) => active_matches(items, query)
            .into_iter()
            .filter(|item| item.task.project_id() == picked)
            .collect(),
    };
    found.into_iter().map(|item| item.task.id()).collect()
}

fn active_matches_with_projects<'a>(
    items: &'a [TaskListItem],
    projects: &[Project],
    query: &str,
) -> Vec<&'a TaskListItem> {
    let mut found = active_matches(items, query);
    let through_project = active_matches(items, "")
        .into_iter()
        .filter(|item| {
            let project = projects
                .iter()
                .find(|project| Some(project.id()) == item.task.project_id());
            !found.contains(item)
                && project.is_some_and(|project| {
                    matches_through_project(
                        query,
                        item.task.name().as_str(),
                        project.name().as_str(),
                    )
                })
        })
        .collect::<Vec<_>>();
    found.extend(through_project);
    found
}

fn active_matches<'a>(items: &'a [TaskListItem], query: &str) -> Vec<&'a TaskListItem> {
    let active = items.iter().filter(|item| !item.task.is_archived());
    search_tasks(active, query, |item| (&item.task, item.latest_work_start))
}

/// Selects the tasks to offer as destinations for a worklog of the source task,
/// from a caller's cached task catalog, in the order of [`search_active_tasks_in`].
/// Archived tasks and the source task are excluded even when the query is empty.
/// A client that doesn't show projects passes none, and then only the tasks'
/// own names count.
pub fn move_candidates_for_tasks(
    items: &[TaskListItem],
    projects: &[Project],
    source_task_id: TaskId,
    query: &str,
) -> Vec<MoveCandidate> {
    active_matches_with_projects(items, projects, query)
        .into_iter()
        .filter(|item| item.task.id() != source_task_id)
        .map(|item| MoveCandidate {
            id: item.task.id(),
            name: item.task.name().to_string(),
        })
        .collect()
}

impl<R: TrackerRepository> TrackerApplication<R> {
    /// IDs of the non-archived tasks in `searched` matching the query, from the
    /// current task catalog.
    pub fn search_active_tasks(&self, query: &str, searched: SearchedProject) -> Vec<TaskId> {
        let items = self.tasks(TaskOrdering::RecentlyWorked);
        search_active_tasks_in(&items, self.projects(), query, searched)
    }

    pub fn all_worklogs(
        &mut self,
        after: Option<&GlobalWorklogCursor>,
    ) -> Result<GlobalWorklogPage, ApplicationError> {
        let page = self.repository.global_worklog_page(after)?;
        if let Some(tracking) = page.tracking.clone() {
            self.adopt_tracking_read(tracking)?;
        }
        for item in &page.task_items {
            self.adopt_task_item(item.clone());
        }
        Ok(page)
    }

    /// Every worklog that overlaps `[from, to)`, across all tasks, with its
    /// task. Archived tasks and the running worklog are included, ordered by
    /// start, then worklog ID. The bounds are canonicalized to microseconds.
    /// The read leaves the cached task catalog and tracking as they are.
    pub fn worklogs_in_range(
        &mut self,
        from: Timestamp,
        to: Timestamp,
    ) -> Result<Vec<TaskWorklog>, ApplicationError> {
        let read = self
            .repository
            .worklogs_in_range(canonical_timestamp(from), canonical_timestamp(to))?;
        self.adopt_projects(read.projects);
        Ok(read.worklogs)
    }

    pub fn worklogs_for_task(
        &mut self,
        task_id: TaskId,
        after: Option<&WorklogCursor>,
    ) -> Result<WorklogPage, ApplicationError> {
        let page = self.repository.worklog_page(task_id, after)?;
        if let Some(adoption) = page.adoption.clone() {
            self.adopt_worklog_page(task_id, adoption)?;
        }
        Ok(page)
    }

    pub fn move_worklog(
        &mut self,
        id: WorklogId,
        expected_source_task_id: TaskId,
        expected: WorklogTimes,
        destination_task_id: TaskId,
    ) -> Result<Worklog, ApplicationError> {
        let expected = canonical_worklog_times(expected);
        let current = match self.repository.find_worklog(id) {
            Ok(Some(worklog)) => worklog,
            Ok(None) => {
                return Err(
                    self.recover_after_worklog_move(RepositoryError::WorklogNotFound { id })
                );
            }
            Err(error) => return Err(self.recover_after_worklog_move(error)),
        };
        if current.task_id() != expected_source_task_id || current.times() != expected {
            return Err(self.recover_after_worklog_move(RepositoryError::WorklogChanged { id }));
        }
        current.moved_to(destination_task_id)?;

        let movement = match self.repository.compare_and_move_worklog(
            id,
            expected_source_task_id,
            expected,
            destination_task_id,
        ) {
            Ok(movement) => movement,
            Err(error) => return Err(self.recover_after_worklog_move(error)),
        };
        self.adopt_worklog_move(expected_source_task_id, movement)
    }

    /// Splits the reviewed worklog at `at` and optionally moves one half.
    ///
    /// The reviewed worklog carries the identity, task and timestamps the
    /// caller saw; the write fails when the stored row differs. The earlier
    /// half keeps the identity and the later half gets `later_id`. Timestamps
    /// are canonicalized to UTC microseconds. Stale and failed writes reload
    /// authoritative state before returning an error.
    pub fn split_worklog(
        &mut self,
        reviewed: &Worklog,
        at: Timestamp,
        later_id: WorklogId,
        movement: Option<WorklogSplitMove>,
        occurred_at: Timestamp,
    ) -> Result<(Worklog, Worklog), ApplicationError> {
        let Some(reviewed) = canonical_worklog(reviewed) else {
            let id = reviewed.id();
            return Err(self.recover_after_worklog_split(RepositoryError::WorklogChanged { id }));
        };
        let (earlier, later) = reviewed.split_at(
            canonical_timestamp(at),
            later_id,
            canonical_timestamp(occurred_at),
            movement,
        )?;
        let split = match self.repository.compare_and_split_worklog(
            reviewed.task_id(),
            reviewed.times(),
            &earlier,
            &later,
        ) {
            Ok(split) => split,
            Err(error) => return Err(self.recover_after_worklog_split(error)),
        };
        self.adopt_worklog_split(&earlier, &later, split)?;
        Ok((earlier, later))
    }

    pub fn correct_worklog(
        &mut self,
        id: WorklogId,
        expected: WorklogTimes,
        replacement: WorklogTimes,
        occurred_at: Timestamp,
    ) -> Result<Worklog, ApplicationError> {
        let expected = canonical_worklog_times(expected);
        let replacement = canonical_worklog_times(replacement);
        let occurred_at = canonical_timestamp(occurred_at);

        let current = match self.repository.find_worklog(id) {
            Ok(Some(worklog)) => worklog,
            Ok(None) => {
                return Err(
                    self.recover_after_worklog_correction(RepositoryError::WorklogNotFound { id })
                );
            }
            Err(error) => return Err(self.recover_after_worklog_correction(error)),
        };
        if current.times() != expected {
            return Err(
                self.recover_after_worklog_correction(RepositoryError::WorklogChanged { id })
            );
        }
        check_worklog_correction(current.times(), replacement, occurred_at)?;

        let correction =
            match self
                .repository
                .compare_and_set_worklog_times(id, expected, replacement)
            {
                Ok(correction) => correction,
                Err(error) => return Err(self.recover_after_worklog_correction(error)),
            };
        let worklog = self.adopt_worklog_correction(correction)?;
        Ok(worklog)
    }

    pub fn delete_completed_worklog(
        &mut self,
        id: WorklogId,
        expected_task_id: TaskId,
        expected: WorklogTimes,
    ) -> Result<Worklog, ApplicationError> {
        let expected = canonical_worklog_times(expected);
        if expected.is_active() {
            return Err(ApplicationError::WorklogDeletionWrite {
                write: RepositoryError::WorklogIsActive { id },
            });
        }
        let deletion = match self.repository.compare_and_delete_completed_worklog(
            id,
            expected_task_id,
            expected,
        ) {
            Ok(deletion) => deletion,
            Err(error) => return Err(self.recover_after_worklog_deletion(error)),
        };
        let worklog = self.adopt_worklog_deletion(deletion);
        Ok(worklog)
    }
}
