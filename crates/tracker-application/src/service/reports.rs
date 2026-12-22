//! Period report queries.

use jiff::{SignedDuration, Timestamp};

use super::TrackerApplication;
use crate::timestamps::canonical_timestamp;
use crate::{ApplicationError, ReportRow, ReportTotals, RepositoryError, TrackerRepository};

impl<R: TrackerRepository> TrackerApplication<R> {
    /// Validates microsecond bounds before reading totals and adopting their scoped state.
    pub fn report_totals(
        &mut self,
        start: Timestamp,
        end: Timestamp,
        now: Timestamp,
    ) -> Result<ReportTotals, ApplicationError> {
        let (start, end, now) = (
            canonical_timestamp(start),
            canonical_timestamp(end),
            canonical_timestamp(now),
        );
        validate_range(start, end)?;
        let read = self
            .repository
            .report_read(start, end, now)
            .map_err(report_error)?;
        let totals = totals_from_rows(read.rows)?;
        self.adopt_tracking_read(read.tracking)?;
        for row in &totals.rows {
            self.replace_task(row.task.clone());
        }
        Ok(totals)
    }

    /// Refreshes task-list totals and the list's tracking indication together.
    /// Clients capture their selected presentation values after this read.
    pub fn task_list_report_totals(
        &mut self,
        start: Timestamp,
        end: Timestamp,
        now: Timestamp,
    ) -> Result<ReportTotals, ApplicationError> {
        let (start, end, now) = (
            canonical_timestamp(start),
            canonical_timestamp(end),
            canonical_timestamp(now),
        );
        validate_range(start, end)?;
        let read = self
            .repository
            .task_list_report_read(start, end, now)
            .map_err(report_error)?;
        let totals = totals_from_rows(read.rows)?;
        self.adopt_task_tracking_resources(read.items, read.active_worklog)?;
        self.adopt_projects(read.projects);
        Ok(totals)
    }
}

fn validate_range(start: Timestamp, end: Timestamp) -> Result<(), ApplicationError> {
    if end <= start {
        Err(ApplicationError::InvalidReportRange)
    } else {
        Ok(())
    }
}

fn report_error(error: RepositoryError) -> ApplicationError {
    match error {
        RepositoryError::ReportDurationOverflow => ApplicationError::ReportDurationOverflow,
        other => ApplicationError::Repository(other),
    }
}

fn totals_from_rows(mut rows: Vec<ReportRow>) -> Result<ReportTotals, ApplicationError> {
    let mut total_us = 0_i64;
    for row in &rows {
        let duration_us = i64::try_from(row.duration.as_micros())
            .map_err(|_| ApplicationError::ReportDurationOverflow)?;
        total_us = total_us
            .checked_add(duration_us)
            .ok_or(ApplicationError::ReportDurationOverflow)?;
    }
    rows.sort_by(|a, b| {
        b.duration
            .cmp(&a.duration)
            .then_with(|| a.task.id().cmp(&b.task.id()))
    });
    Ok(ReportTotals {
        rows,
        total: SignedDuration::from_micros(total_us),
    })
}
