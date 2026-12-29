//! Backend-neutral application use cases for tasks and time tracking.

pub mod calendar_reports;
pub mod day_overview;
pub mod project_totals;
pub mod switch_times;
pub mod task_query;
pub mod task_search;
pub mod timestamps;
pub mod worklog_correction;
pub mod worklog_days;

mod error;
mod model;
mod repository;
mod service;

pub use error::{
    ApplicationError, ApplicationFailure, ApplicationFailureCategory, ApplicationFailureSource,
};
pub use model::{
    ClearActiveTaskOutcome, GlobalWorklogCursor, GlobalWorklogPage, MoveCandidate, ReportRow,
    ReportTotals, SearchedProject, SetActiveTaskOutcome, TaskListItem, TaskOrdering, TaskWorklog,
    WORKLOG_PAGE_SIZE, WorklogCursor, WorklogPage, WorklogPageAdoption,
};
pub use repository::{
    ActiveTrackingRead, InactiveTaskArchive, InactiveTaskPreviewRead, ReportRead, RepositoryError,
    TaskListRead, TaskListReportRead, TrackerRepository, WorklogCorrection, WorklogDeletion,
    WorklogMove, WorklogRangeRead, WorklogSplit,
};
pub use service::{TrackerApplication, TrackerApplicationService};
pub use service::{move_candidates_for_tasks, search_active_tasks_in};

#[cfg(test)]
mod test_support;
#[cfg(test)]
mod tests;
