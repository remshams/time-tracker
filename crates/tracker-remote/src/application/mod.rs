//! Remote resource reads and shared command recovery.

mod daily_notes;
mod decoding;
mod error;
mod projects;
mod remote_application;
mod reports;
mod session;
mod tasks;
mod tracking;
mod worklog_range;
mod worklogs;

use std::{
    collections::{HashMap, HashSet},
    time::Instant,
};

use crate::{RemoteError, transport::Transport};
#[cfg(test)]
use jiff::SignedDuration;
use jiff::Timestamp;
use reqwest::{Method, StatusCode};
use tracker_application::timestamps::canonical_timestamp as canonical;
use tracker_application::{
    ApplicationError, ApplicationFailureCategory, ApplicationFailureSource, ClearActiveTaskOutcome,
    GlobalWorklogCursor, GlobalWorklogPage, MoveCandidate, SetActiveTaskOutcome, TaskListItem,
    TaskOrdering, WorklogCursor, WorklogPage,
};
use tracker_domain::{
    ActiveWorklog, InactivityPeriod, Task, TaskId, TaskName, Tracker, TrackingState, Worklog,
    WorklogId, WorklogSplitMove, WorklogTimes,
};
use tracker_protocol::{
    ArchiveInactiveTasksRequest, CreateTaskRequest, DailyOverviewDto, DeleteWorklogRequest,
    ErrorCode, ErrorDto, HealthDto, InactiveTaskPreviewDto, MutationDto, MutationResultDto,
    ReportDto, SetTrackingRequest, SplitWorklogRequest, TaskChangeRequest, TaskDto,
    TaskListStateDto, TaskResourceDto, TrackingDto, WorklogChangeRequest, WorklogDto,
    WorklogPageDto, WorklogSplitMoveDto, WriteGuard,
};

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum RemoteFailureKind {
    Unavailable,
    Conflict,
    Protocol,
}

/// An inactive-task preview retained by the adapter for later confirmation.
///
/// Deserializing a saved token runs the same checks as decoding a server preview. A token
/// with an invalid period, a non-canonical cutoff, or candidates that disagree with the count
/// fails to load. Serialization writes the protocol DTO unchanged.
#[derive(Debug, Clone, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
#[serde(try_from = "InactiveTaskPreviewDto", into = "InactiveTaskPreviewDto")]
pub struct InactiveTaskPreview {
    dto: InactiveTaskPreviewDto,
    candidate_ids: Vec<TaskId>,
}

impl InactiveTaskPreview {
    fn validated(dto: InactiveTaskPreviewDto) -> Result<Self, ApplicationError> {
        let candidate_ids = validate_inactive_preview(&dto)?;
        Ok(Self { dto, candidate_ids })
    }
}

impl TryFrom<InactiveTaskPreviewDto> for InactiveTaskPreview {
    type Error = &'static str;

    fn try_from(dto: InactiveTaskPreviewDto) -> Result<Self, Self::Error> {
        Self::validated(dto).map_err(|_| "invalid inactive task preview")
    }
}

impl From<InactiveTaskPreview> for InactiveTaskPreviewDto {
    fn from(preview: InactiveTaskPreview) -> Self {
        preview.dto
    }
}

impl InactiveTaskPreview {
    /// Returns the preview cutoff retained for later confirmation.
    pub fn as_of(&self) -> Timestamp {
        self.dto.as_of
    }

    /// Returns the inactivity threshold retained by the preview.
    pub fn inactive_days(&self) -> u32 {
        self.dto.inactive_days
    }

    /// Returns the candidate count reported with the captured preview.
    pub fn count(&self) -> usize {
        self.dto.count
    }
}

pub use error::SERVER_UPDATE_REQUIRED;
pub use remote_application::RemoteApplication;

use reports::ReportsClient;
use session::RemoteSession;
use tasks::TasksClient;
use tracking::TrackingClient;
use worklogs::WorklogsClient;

struct HistoryRead {
    worklogs: Vec<Worklog>,
    next_cursor: Option<GlobalWorklogCursor>,
}

use decoding::{
    clear_tracking_result, decode_active, decode_history, decode_task_item, decode_task_list_state,
    set_tracking_result, task_result, validate_inactive_preview, validate_report, worklog_result,
    worklog_split_result,
};
use error::{classify_error, map_application_error, map_write_error, protocol_failure};

#[cfg(test)]
mod id_validation_tests;
#[cfg(test)]
mod resource_tests;
#[cfg(test)]
mod tests;
