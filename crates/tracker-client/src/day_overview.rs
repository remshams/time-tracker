use crate::TrackerBackend;
use jiff::Timestamp;
use jiff::tz::TimeZone;
use tracker_application::ApplicationError;
use tracker_application::day_overview::{OverviewDay, day_overview, day_overview_range};

impl TrackerBackend {
    /// The day overview: the last seven local days of `timezone`, oldest
    /// first with today last, across all tasks. `now` ends the running
    /// worklog and picks today.
    pub async fn day_overview(
        &mut self,
        timezone: &TimeZone,
        now: Timestamp,
    ) -> Result<Vec<OverviewDay>, ApplicationError> {
        let (from, to) = day_overview_range(timezone, now)?;
        let worklogs = self.worklogs_in_range(from, to).await?;
        Ok(day_overview(&worklogs, timezone, now)?)
    }
}
