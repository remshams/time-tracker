//! Aggregate resource reads captured under one server operation lock. Each
//! returns the projects that the application adopted from the same read.

use axum::Json;
use axum::extract::rejection::QueryRejection;
use axum::extract::{Query, State};
use jiff::Timestamp;
use serde::Deserialize;
use tracker_application::TaskOrdering;
use tracker_application::timestamps::canonical_timestamp;
use tracker_protocol::{DailyOverviewDto, ReportDto, TaskDto, TaskListStateDto, WorklogRangeDto};

use crate::core::{Shared, lock};
use crate::error::{ApiResult, query_payload};
use crate::reports::ReportQuery;

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct TaskListQuery {}

/// Captures the full catalog and active tracking from one SQLite read
/// version. Rejects any query parameter.
pub(super) async fn task_list_state(
    State(shared): State<Shared>,
    input: Result<Query<TaskListQuery>, QueryRejection>,
) -> ApiResult<TaskListStateDto> {
    query_payload(input)?;
    let mut core = lock(&shared)?;
    core.app.refresh_task_list()?;
    Ok(Json(TaskListStateDto {
        tasks: core
            .app
            .tasks(TaskOrdering::RecentlyCreated)
            .iter()
            .map(TaskDto::from)
            .collect(),
        active_worklog: core.active_worklog(),
        projects: core.projects(),
    }))
}

/// Includes archived tasks and preserves the independent report's interval semantics.
pub(super) async fn daily_overview(
    State(shared): State<Shared>,
    input: Result<Query<ReportQuery>, QueryRejection>,
) -> ApiResult<DailyOverviewDto> {
    let query = query_payload(input)?;
    let (start, end, now) = query.canonical();
    let mut core = lock(&shared)?;
    let totals = core.app.task_list_report_totals(start, end, now)?;
    Ok(Json(DailyOverviewDto {
        tasks: core
            .app
            .tasks(TaskOrdering::RecentlyCreated)
            .iter()
            .map(TaskDto::from)
            .collect(),
        active_worklog: core.active_worklog(),
        projects: core.projects(),
        totals: ReportDto::from_totals(&totals, start, end, now),
    }))
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct RangeQuery {
    #[serde(with = "tracker_protocol::timestamp::serde_text")]
    from: Timestamp,
    #[serde(with = "tracker_protocol::timestamp::serde_text")]
    to: Timestamp,
}

/// Every worklog that overlaps `[from, to)` across all tasks, archived ones
/// included, with each of their tasks once. Echoes the bounds at microsecond
/// precision. An empty or reversed range has no worklogs.
pub(super) async fn worklog_range(
    State(shared): State<Shared>,
    input: Result<Query<RangeQuery>, QueryRejection>,
) -> ApiResult<WorklogRangeDto> {
    let query = query_payload(input)?;
    let (from, to) = (
        canonical_timestamp(query.from),
        canonical_timestamp(query.to),
    );
    let mut core = lock(&shared)?;
    let rows = core.app.worklogs_in_range(from, to)?;
    Ok(Json(WorklogRangeDto::from_rows(
        from,
        to,
        &rows,
        core.app.projects(),
    )))
}
