//! The worklog range read, with its response checked against the request that
//! produced it.

use std::collections::{HashMap, HashSet};

use jiff::Timestamp;
use tracker_application::{TaskWorklog, WorklogRangeRead};
use tracker_domain::{Task, TaskId, WorklogId};
use tracker_protocol::WorklogRangeDto;
use tracker_protocol::timestamp::format_with_offset;

use super::decoding::{app_decode_task, app_decode_worklog, decode_projects};
use super::error::map_write_error;
use super::{
    ApplicationError, RemoteApplication, canonical, map_application_error, protocol_failure,
};

/// Decodes the worklogs of a range and requires them to answer the request:
/// the echoed bounds match, each task and each worklog appears once, and
/// every worklog has its task and overlaps the range, and every task's
/// project is among the projects.
fn decode_worklog_range(
    dto: WorklogRangeDto,
    from: Timestamp,
    to: Timestamp,
) -> Result<WorklogRangeRead, ApplicationError> {
    if dto.from != from || dto.to != to {
        return Err(protocol_failure("worklog range is for other bounds"));
    }
    let mut tasks: HashMap<TaskId, Task> = HashMap::new();
    for task in dto.tasks {
        let task = app_decode_task(task)?;
        if tasks.insert(task.id(), task).is_some() {
            return Err(protocol_failure("duplicate task in worklog range"));
        }
    }
    let projects = decode_projects(dto.projects, tasks.values())
        .map_err(|error| protocol_failure(&error.to_string()))?;
    let mut worklog_ids: HashSet<WorklogId> = HashSet::new();
    let worklogs = dto
        .worklogs
        .into_iter()
        .map(|worklog| {
            let worklog = app_decode_worklog(worklog)?;
            if !worklog_ids.insert(worklog.id()) {
                return Err(protocol_failure("duplicate worklog in worklog range"));
            }
            if worklog.start() >= to || worklog.end().is_some_and(|end| end <= from) {
                return Err(protocol_failure("worklog outside the range"));
            }
            let task = tasks
                .get(&worklog.task_id())
                .ok_or_else(|| protocol_failure("worklog range misses a task"))?;
            Ok(TaskWorklog {
                task: task.clone(),
                worklog,
            })
        })
        .collect::<Result<_, _>>()?;
    Ok(WorklogRangeRead { worklogs, projects })
}

impl RemoteApplication {
    /// Every worklog that overlaps `[from, to)`, across all tasks, with its
    /// task. The bounds are canonicalized to microseconds. The read leaves
    /// the cached tasks and tracking as they are and adopts its projects.
    ///
    /// A server without the range read answers with a bare 404, which is
    /// reported as a server that needs an update.
    pub async fn worklogs_in_range(
        &mut self,
        from: Timestamp,
        to: Timestamp,
    ) -> Result<Vec<TaskWorklog>, ApplicationError> {
        let (from, to) = (canonical(from), canonical(to));
        self.session
            .ensure_version()
            .await
            .map_err(|error| map_application_error(&error, None))?;
        let mut url = self.session.url("v1/state/worklog-range");
        url.query_pairs_mut()
            .append_pair("from", &format_with_offset(from))
            .append_pair("to", &format_with_offset(to));
        let dto: WorklogRangeDto = self
            .session
            .get(url)
            .await
            .map_err(|error| map_write_error(&error, None))?;
        let read = decode_worklog_range(dto, from, to)?;
        self.projects.adopt(read.projects);
        self.session.confirmed();
        Ok(read.worklogs)
    }
}

#[cfg(test)]
mod tests {
    use tracker_application::ApplicationFailureSource;
    use tracker_domain::{TaskName, Worklog};
    use tracker_protocol::{TaskDto, WorklogDto};

    use super::*;

    fn at(seconds: i64) -> Timestamp {
        Timestamp::from_second(seconds).unwrap()
    }

    fn task() -> Task {
        Task::create(TaskId::generate(), TaskName::new("Review").unwrap(), at(0))
    }

    fn worklog(task: &Task, start: i64, end: Option<i64>) -> Worklog {
        Worklog::new(WorklogId::generate(), task.id(), at(start), end.map(at)).unwrap()
    }

    fn range(tasks: &[&Task], worklogs: &[&Worklog]) -> WorklogRangeDto {
        WorklogRangeDto {
            from: at(100),
            to: at(200),
            tasks: tasks.iter().map(|task| TaskDto::from(*task)).collect(),
            worklogs: worklogs
                .iter()
                .map(|worklog| WorklogDto::from(*worklog))
                .collect(),
            projects: Vec::new(),
        }
    }

    fn assert_protocol(dto: WorklogRangeDto, message: &str) {
        let error = decode_worklog_range(dto, at(100), at(200)).unwrap_err();
        assert_eq!(
            error.failure().source(),
            ApplicationFailureSource::RemoteProtocol
        );
        assert!(error.to_string().contains(message), "{error}");
    }

    #[test]
    fn worklogs_inside_the_range_come_with_their_tasks() {
        let review = task();
        let edges = [worklog(&review, 50, Some(101)), worklog(&review, 199, None)];
        let decoded =
            decode_worklog_range(range(&[&review], &[&edges[0], &edges[1]]), at(100), at(200))
                .unwrap()
                .worklogs;
        assert_eq!(
            decoded,
            edges
                .iter()
                .map(|worklog| TaskWorklog {
                    task: review.clone(),
                    worklog: worklog.clone(),
                })
                .collect::<Vec<_>>()
        );
    }

    #[test]
    fn a_range_that_contradicts_the_request_is_a_protocol_failure() {
        let review = task();
        let inside = worklog(&review, 120, Some(130));
        let mut other_from = range(&[&review], &[&inside]);
        other_from.from = at(99);
        assert_protocol(other_from, "worklog range is for other bounds");
        let mut other_to = range(&[&review], &[&inside]);
        other_to.to = at(201);
        assert_protocol(other_to, "worklog range is for other bounds");
        assert_protocol(
            range(&[&review, &review], &[&inside]),
            "duplicate task in worklog range",
        );
        assert_protocol(
            range(&[&review], &[&inside, &inside]),
            "duplicate worklog in worklog range",
        );
        assert_protocol(range(&[], &[&inside]), "worklog range misses a task");
        for outside in [
            worklog(&review, 50, Some(100)),
            worklog(&review, 200, None),
            worklog(&review, 200, Some(250)),
        ] {
            assert_protocol(range(&[&review], &[&outside]), "worklog outside the range");
        }
        let mut bad_task = range(&[&review], &[]);
        bad_task.tasks[0].name = String::new();
        assert_protocol(bad_task, "invalid task name");
        let mut bad_worklog = range(&[&review], &[&inside]);
        bad_worklog.worklogs[0].id = "w1".into();
        assert_protocol(bad_worklog, "invalid worklog id");
    }
}
