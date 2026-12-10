use crate::TrackerBackend;
use chrono::{DateTime, Utc};
use chrono_tz::Tz;
use tracker_application::ApplicationError;
use tracker_application::day_overview::{OverviewDay, day_overview, day_overview_range};

impl TrackerBackend {
    /// The day overview: the last seven local days of `timezone`, oldest
    /// first with today last, across all tasks. `now` ends the running
    /// worklog and picks today.
    pub async fn day_overview(
        &mut self,
        timezone: Tz,
        now: DateTime<Utc>,
    ) -> Result<Vec<OverviewDay>, ApplicationError> {
        let (from, to) = day_overview_range(timezone, now)?;
        let worklogs = self.worklogs_in_range(from, to).await?;
        Ok(day_overview(&worklogs, timezone, now)?)
    }
}
