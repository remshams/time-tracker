use crate::{ClientReport, ClientReportRow, RefreshError, TrackerBackend};
use jiff::{SignedDuration, Timestamp};
use tracker_application::timestamps::canonical_timestamp;
use tracker_application::{ApplicationError, ReportRow, ReportTotals};

impl TrackerBackend {
    pub async fn report(
        &mut self,
        start: Timestamp,
        end: Timestamp,
        now: Timestamp,
    ) -> Result<ClientReport, ApplicationError> {
        let now = canonical_timestamp(now);
        match self {
            Self::Local(application) => {
                let totals = application.report_totals(start, end, now)?;
                Ok(local_report(totals, now))
            }
            Self::Remote(application) => {
                let report = application.task_totals(start, end, now).await?;
                remote_report(report)
            }
        }
    }

    /// Returns totals with their tasks. Remote rows whose task is not cached read it once.
    pub async fn report_totals(
        &mut self,
        start: Timestamp,
        end: Timestamp,
        now: Timestamp,
    ) -> Result<ReportTotals, ApplicationError> {
        if let Self::Local(application) = self {
            return application.report_totals(start, end, now);
        }
        let report = self.report(start, end, now).await?;
        let mut rows = Vec::with_capacity(report.rows.len());
        for row in report.rows {
            let task = match self.task(row.task_id) {
                Some(task) => task.clone(),
                None => self.read_task(row.task_id).await?.task,
            };
            rows.push(ReportRow {
                task,
                duration: row.duration,
            });
        }
        Ok(ReportTotals {
            rows,
            total: report.total,
        })
    }

    /// Refreshes the task list together with the totals for one interval.
    pub async fn refresh_task_list_with_totals(
        &mut self,
        start: Timestamp,
        end: Timestamp,
        now: Timestamp,
    ) -> Result<ClientReport, RefreshError> {
        let now = canonical_timestamp(now);
        match self {
            Self::Local(application) => {
                let totals = application.task_list_report_totals(start, end, now)?;
                Ok(local_report(totals, now))
            }
            Self::Remote(application) => {
                application
                    .refresh_task_list_with_totals(start, end, now)
                    .await?;
                let report = application.report_observation().cloned().ok_or_else(|| {
                    ApplicationError::RemoteProtocol("Report resource was not loaded".into())
                })?;
                remote_report(report).map_err(RefreshError::Local)
            }
        }
    }
}

fn local_report(totals: ReportTotals, now: Timestamp) -> ClientReport {
    ClientReport {
        rows: totals
            .rows
            .into_iter()
            .map(|row| ClientReportRow {
                task_id: row.task.id(),
                duration: row.duration,
            })
            .collect(),
        total: totals.total,
        now,
    }
}

fn remote_report(report: tracker_protocol::ReportDto) -> Result<ClientReport, ApplicationError> {
    let rows = report
        .rows
        .into_iter()
        .map(|row| {
            Ok(ClientReportRow {
                task_id: row.task_id.parse().map_err(|_| {
                    ApplicationError::RemoteProtocol("Invalid report task identifier".into())
                })?,
                duration: SignedDuration::from_micros(row.duration_us),
            })
        })
        .collect::<Result<Vec<_>, ApplicationError>>()?;
    Ok(ClientReport {
        rows,
        total: SignedDuration::from_micros(report.total_us),
        now: report.now,
    })
}
