use tracker_application::timestamps::canonical_worklog;

use super::{
    ApplicationError, DeleteWorklogRequest, GlobalWorklogCursor, GlobalWorklogPage, HistoryRead,
    Method, RemoteApplication, RemoteSession, SplitWorklogRequest, TaskId, Timestamp, Worklog,
    WorklogChangeRequest, WorklogCursor, WorklogId, WorklogPage, WorklogPageDto, WorklogSplitMove,
    WorklogSplitMoveDto, WorklogTimes, canonical, decode_history, map_application_error,
    protocol_failure, worklog_result, worklog_split_result,
};

/// Worklog protocol operations and response validation.
pub(super) struct WorklogsClient;

impl WorklogsClient {
    pub(super) async fn history(
        &mut self,
        session: &mut RemoteSession,
        task_id: Option<TaskId>,
        after: Option<(WorklogId, i64)>,
    ) -> Result<HistoryRead, ApplicationError> {
        session
            .ensure_version()
            .await
            .map_err(|error| map_application_error(&error, None))?;
        let mut url = session.url("v1/worklogs");
        if let Some(id) = task_id {
            url.query_pairs_mut()
                .append_pair("task_id", &id.to_string());
        }
        if let Some((id, revision)) = after {
            url.query_pairs_mut()
                .append_pair("after_id", &id.to_string())
                .append_pair("after_revision", &revision.to_string());
        }
        let dto: WorklogPageDto = session
            .get(url)
            .await
            .map_err(|error| map_application_error(&error, None))?;
        let decoded = decode_history(&dto, task_id).map_err(|error| {
            session.record_error(error.clone());
            map_application_error(&error, None)
        })?;
        session.confirmed();
        Ok(decoded)
    }

    pub(super) async fn worklogs_for_task(
        &mut self,
        session: &mut RemoteSession,
        task_id: TaskId,
        after: Option<&WorklogCursor>,
    ) -> Result<WorklogPage, ApplicationError> {
        let dto = self
            .history(
                session,
                Some(task_id),
                after.map(|cursor| (cursor.id, cursor.revision)),
            )
            .await?;
        Ok(WorklogPage {
            worklogs: dto.worklogs,
            next_cursor: dto.next_cursor.map(|cursor| WorklogCursor {
                id: cursor.id,
                revision: cursor.revision,
            }),
            adoption: None,
        })
    }

    pub(super) async fn all_worklogs(
        &mut self,
        session: &mut RemoteSession,
        after: Option<&GlobalWorklogCursor>,
    ) -> Result<GlobalWorklogPage, ApplicationError> {
        let dto = self
            .history(
                session,
                None,
                after.map(|cursor| (cursor.id, cursor.revision)),
            )
            .await?;
        Ok(GlobalWorklogPage {
            next_cursor: dto.next_cursor,
            task_items: vec![],
            tracking: None,
            worklogs: dto.worklogs,
        })
    }

    pub(super) async fn move_worklog(
        &mut self,
        session: &mut RemoteSession,
        id: WorklogId,
        expected: WorklogTimes,
        destination_task_id: TaskId,
        body: &WorklogChangeRequest,
    ) -> Result<Worklog, ApplicationError> {
        session
            .mutation(
                Method::PATCH,
                &format!("v1/worklogs/{id}"),
                body,
                body.guard(),
                Some(id),
                |result| {
                    let worklog = worklog_result(result, id)?;
                    if !original_worklog_matches(&worklog, Some(destination_task_id), expected) {
                        return Err(protocol_failure("moved worklog contradicts command"));
                    }
                    Ok(worklog)
                },
            )
            .await
    }

    pub(super) async fn split_worklog(
        &mut self,
        session: &mut RemoteSession,
        expected: &(Worklog, Worklog),
        body: &SplitWorklogRequest,
    ) -> Result<(Worklog, Worklog), ApplicationError> {
        let id = expected.0.id();
        session
            .mutation(
                Method::POST,
                &format!("v1/worklogs/{id}/split"),
                body,
                &body.guard,
                Some(id),
                |result| worklog_split_result(result, expected),
            )
            .await
    }

    pub(super) async fn correct_worklog(
        &mut self,
        session: &mut RemoteSession,
        id: WorklogId,
        replacement: WorklogTimes,
        body: &WorklogChangeRequest,
    ) -> Result<Worklog, ApplicationError> {
        session
            .mutation(
                Method::PATCH,
                &format!("v1/worklogs/{id}"),
                body,
                body.guard(),
                Some(id),
                |result| {
                    let worklog = worklog_result(result, id)?;
                    // The request names no task, so only the identity and new times are checked.
                    if !original_worklog_matches(&worklog, None, replacement) {
                        return Err(protocol_failure("corrected worklog contradicts command"));
                    }
                    Ok(worklog)
                },
            )
            .await
    }

    pub(super) async fn delete_completed_worklog(
        &mut self,
        session: &mut RemoteSession,
        id: WorklogId,
        expected_task_id: TaskId,
        expected: WorklogTimes,
        body: &DeleteWorklogRequest,
    ) -> Result<Worklog, ApplicationError> {
        session
            .mutation(
                Method::DELETE,
                &format!("v1/worklogs/{id}"),
                body,
                &body.guard,
                Some(id),
                |result| {
                    let worklog = worklog_result(result, id)?;
                    if !original_worklog_matches(&worklog, Some(expected_task_id), expected) {
                        return Err(protocol_failure("deleted worklog contradicts command"));
                    }
                    Ok(worklog)
                },
            )
            .await
    }
}

impl RemoteApplication {
    pub async fn worklogs_for_task(
        &mut self,
        task_id: TaskId,
        after: Option<&WorklogCursor>,
    ) -> Result<WorklogPage, ApplicationError> {
        self.worklogs
            .worklogs_for_task(&mut self.session, task_id, after)
            .await
    }

    pub async fn all_worklogs(
        &mut self,
        after: Option<&GlobalWorklogCursor>,
    ) -> Result<GlobalWorklogPage, ApplicationError> {
        self.worklogs.all_worklogs(&mut self.session, after).await
    }

    pub async fn move_worklog(
        &mut self,
        id: WorklogId,
        expected_source_task_id: TaskId,
        expected: WorklogTimes,
        destination_task_id: TaskId,
    ) -> Result<Worklog, ApplicationError> {
        self.session.begin_command();
        let body = WorklogChangeRequest::Move {
            expected_task_id: expected_source_task_id.to_string(),
            expected_start: canonical(expected.start()),
            expected_end: expected.end().map(canonical),
            destination_task_id: destination_task_id.to_string(),
            guard: Self::guard(),
        };
        let result = self
            .worklogs
            .move_worklog(&mut self.session, id, expected, destination_task_id, &body)
            .await;
        self.finish_mutation(result).await
    }

    /// Splits the reviewed worklog at `at` and optionally moves one half.
    ///
    /// The halves are validated locally before the request and the receipt
    /// must return exactly those halves.
    pub async fn split_worklog(
        &mut self,
        reviewed: &Worklog,
        at: Timestamp,
        later_id: WorklogId,
        movement: Option<WorklogSplitMove>,
        occurred_at: Timestamp,
    ) -> Result<(Worklog, Worklog), ApplicationError> {
        self.session.begin_command();
        let Some(reviewed) = canonical_worklog(reviewed) else {
            let id = reviewed.id();
            return Err(tracker_application::RepositoryError::WorklogChanged { id }.into());
        };
        let expected =
            reviewed.split_at(canonical(at), later_id, canonical(occurred_at), movement)?;
        let body = SplitWorklogRequest {
            expected_task_id: reviewed.task_id().to_string(),
            expected_start: reviewed.start(),
            expected_end: reviewed.end(),
            split_at: expected.1.start(),
            later_worklog_id: later_id.to_string(),
            movement: movement.map(|movement| WorklogSplitMoveDto {
                half: movement.half.into(),
                destination_task_id: movement.destination_task_id.to_string(),
            }),
            occurred_at: canonical(occurred_at),
            guard: Self::guard(),
        };
        let result = self
            .worklogs
            .split_worklog(&mut self.session, &expected, &body)
            .await;
        self.finish_mutation(result).await
    }

    pub async fn correct_worklog(
        &mut self,
        id: WorklogId,
        expected: WorklogTimes,
        replacement: WorklogTimes,
        occurred_at: Timestamp,
    ) -> Result<Worklog, ApplicationError> {
        self.session.begin_command();
        let body = WorklogChangeRequest::Correct {
            expected_start: canonical(expected.start()),
            expected_end: expected.end().map(canonical),
            replacement_start: canonical(replacement.start()),
            replacement_end: replacement.end().map(canonical),
            occurred_at: canonical(occurred_at),
            guard: Self::guard(),
        };
        let result = self
            .worklogs
            .correct_worklog(&mut self.session, id, replacement, &body)
            .await;
        self.finish_mutation(result).await
    }

    pub async fn delete_completed_worklog(
        &mut self,
        id: WorklogId,
        expected_task_id: TaskId,
        expected: WorklogTimes,
    ) -> Result<Worklog, ApplicationError> {
        self.session.begin_command();
        let end = expected
            .end()
            .ok_or_else(|| ApplicationError::active_worklog(id))?;
        let body = DeleteWorklogRequest {
            expected_task_id: expected_task_id.to_string(),
            expected_start: canonical(expected.start()),
            expected_end: canonical(end),
            guard: Self::guard(),
        };
        let result = self
            .worklogs
            .delete_completed_worklog(&mut self.session, id, expected_task_id, expected, &body)
            .await;
        self.finish_mutation(result).await
    }
}

fn original_worklog_matches(
    worklog: &Worklog,
    expected_task: Option<TaskId>,
    expected: WorklogTimes,
) -> bool {
    expected_task.is_none_or(|id| id == worklog.task_id())
        && worklog.start() == canonical(expected.start())
        && worklog.end() == expected.end().map(canonical)
}
