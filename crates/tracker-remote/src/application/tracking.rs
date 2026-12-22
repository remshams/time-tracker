use super::{
    ApplicationError, ClearActiveTaskOutcome, Method, RemoteApplication, RemoteError,
    RemoteSession, SetActiveTaskOutcome, SetTrackingRequest, TaskId, Timestamp, TrackingDto,
    TrackingState, WorklogId, canonical, clear_tracking_result, decode_active,
    map_application_error, protocol_failure, set_tracking_result,
};

/// Tracking protocol operations and the confirmed active worklog.
#[derive(Default)]
pub(super) struct TrackingClient {
    tracking_observation: Option<TrackingState>,
}

impl TrackingClient {
    pub(super) async fn refresh_tracking(
        &mut self,
        session: &mut RemoteSession,
    ) -> Result<(), RemoteError> {
        session.ensure_version().await?;
        let dto: TrackingDto = session.read("v1/tracking").await?;
        let (_, tracking) =
            decode_active(dto.active_worklog).map_err(|error| session.record_error(error))?;
        self.adopt(tracking);
        session.confirmed();
        Ok(())
    }

    pub(super) fn current_tracking(&self) -> &TrackingState {
        self.tracking_observation
            .as_ref()
            .unwrap_or(&TrackingState::Idle)
    }

    pub(super) fn tracking_observation(&self) -> Option<&TrackingState> {
        self.tracking_observation.as_ref()
    }

    pub(super) fn adopt(&mut self, state: TrackingState) {
        self.tracking_observation = Some(state);
    }

    pub(super) async fn set_active_task(
        &mut self,
        session: &mut RemoteSession,
        task_id: TaskId,
        new_id: WorklogId,
        expected_active: Option<WorklogId>,
        body: &SetTrackingRequest,
    ) -> Result<SetActiveTaskOutcome, ApplicationError> {
        session
            .mutation(
                Method::PUT,
                "v1/tracking",
                body,
                &body.guard,
                None,
                |result| {
                    let outcome = set_tracking_result(result, task_id, new_id, expected_active)?;
                    let valid = match &outcome {
                        SetActiveTaskOutcome::Started { worklog } => {
                            worklog.start() == body.occurred_at
                        }
                        SetActiveTaskOutcome::Switched { stopped, started } => {
                            stopped.end() == Some(body.occurred_at)
                                && started.start() == body.occurred_at
                        }
                        SetActiveTaskOutcome::AlreadyActive { worklog } => {
                            expected_active == Some(worklog.id())
                        }
                    };
                    if !valid {
                        return Err(protocol_failure("tracking result contradicts command"));
                    }
                    Ok(outcome)
                },
            )
            .await
    }

    pub(super) async fn clear_active_task(
        &mut self,
        session: &mut RemoteSession,
        expected_active: WorklogId,
        body: &SetTrackingRequest,
    ) -> Result<ClearActiveTaskOutcome, ApplicationError> {
        session
            .mutation(
                Method::PUT,
                "v1/tracking",
                body,
                &body.guard,
                Some(expected_active),
                |result| {
                    let outcome = clear_tracking_result(result, expected_active)?;
                    let valid = match &outcome {
                        ClearActiveTaskOutcome::Stopped { worklog } => {
                            worklog.end() == Some(body.occurred_at)
                        }
                        // Another client may have stopped the timer first.
                        ClearActiveTaskOutcome::AlreadyIdle => true,
                    };
                    if !valid {
                        return Err(protocol_failure("stopped worklog contradicts command"));
                    }
                    Ok(outcome)
                },
            )
            .await
    }
}

impl RemoteApplication {
    pub async fn refresh_tracking(&mut self) -> Result<(), RemoteError> {
        self.tracking.refresh_tracking(&mut self.session).await
    }

    pub fn current_tracking(&self) -> &TrackingState {
        self.tracking.current_tracking()
    }

    /// Returns the confirmed tracking state, or `None` before the first tracking read.
    pub fn tracking_observation(&self) -> Option<&TrackingState> {
        self.tracking.tracking_observation()
    }

    /// Reads tracking once so a command without a reviewed timer names the one it replaces.
    async fn establish_tracking_baseline(&mut self) -> Result<(), ApplicationError> {
        self.refresh_task_list()
            .await
            .map_err(|error| map_application_error(&error, None))
    }

    pub async fn set_active_task(
        &mut self,
        task_id: TaskId,
        occurred_at: Timestamp,
    ) -> Result<SetActiveTaskOutcome, ApplicationError> {
        self.session.begin_command();
        if self.tracking_observation().is_none() {
            self.establish_tracking_baseline().await?;
        }
        self.set_active_task_with_expected_active(
            task_id,
            active_id(self.current_tracking()),
            occurred_at,
        )
        .await
    }

    /// Sends the active worklog the caller reviewed; the server rejects the switch if it changed.
    pub async fn set_active_task_with_expected_active(
        &mut self,
        task_id: TaskId,
        expected_active: Option<WorklogId>,
        occurred_at: Timestamp,
    ) -> Result<SetActiveTaskOutcome, ApplicationError> {
        self.session.begin_command();
        let new_id = WorklogId::generate();
        let body = SetTrackingRequest {
            task_id: Some(task_id.to_string()),
            worklog_id: Some(new_id.to_string()),
            expected_active: expected_active.map(|id| id.to_string()),
            occurred_at: canonical(occurred_at),
            guard: Self::guard(),
        };
        let result = self
            .tracking
            .set_active_task(&mut self.session, task_id, new_id, expected_active, &body)
            .await;
        self.finish_mutation(result).await
    }

    pub async fn clear_active_task(
        &mut self,
        expected_active: WorklogId,
        occurred_at: Timestamp,
    ) -> Result<ClearActiveTaskOutcome, ApplicationError> {
        self.session.begin_command();
        let body = SetTrackingRequest {
            task_id: None,
            worklog_id: None,
            expected_active: Some(expected_active.to_string()),
            occurred_at: canonical(occurred_at),
            guard: Self::guard(),
        };
        let result = self
            .tracking
            .clear_active_task(&mut self.session, expected_active, &body)
            .await;
        self.finish_mutation(result).await
    }
}

fn active_id(state: &TrackingState) -> Option<WorklogId> {
    match state {
        TrackingState::Idle => None,
        TrackingState::Running { worklog } => Some(worklog.id()),
    }
}
