//! Report queries with canonical microsecond timestamps.

use axum::Json;
use axum::extract::rejection::QueryRejection;
use axum::extract::{Query, State};
use jiff::Timestamp;
use serde::Deserialize;
use tracker_application::timestamps::canonical_timestamp;
use tracker_protocol::ReportDto;

use crate::core::{Shared, lock};
use crate::error::{ApiResult, query_payload};

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct ReportQuery {
    #[serde(with = "tracker_protocol::timestamp::serde_text")]
    start: Timestamp,
    #[serde(with = "tracker_protocol::timestamp::serde_text")]
    end: Timestamp,
    #[serde(with = "tracker_protocol::timestamp::serde_text")]
    now: Timestamp,
}

impl ReportQuery {
    /// Returns the start, end, and cutoff at canonical microsecond precision.
    pub(super) fn canonical(&self) -> (Timestamp, Timestamp, Timestamp) {
        (
            canonical_timestamp(self.start),
            canonical_timestamp(self.end),
            canonical_timestamp(self.now),
        )
    }
}

/// Echoes the same microsecond bounds and cutoff used to compute report totals.
pub(super) async fn report(
    State(shared): State<Shared>,
    input: Result<Query<ReportQuery>, QueryRejection>,
) -> ApiResult<ReportDto> {
    let query = query_payload(input)?;
    let (start, end, now) = query.canonical();
    let mut core = lock(&shared)?;
    let totals = core.app.report_totals(start, end, now)?;
    Ok(Json(ReportDto::from_totals(&totals, start, end, now)))
}
