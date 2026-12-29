//! The tracked time of each project, added up from the time of its tasks.
//!
//! A worklog counts for the project of its task (ADR 0059), so a client that
//! has a total per task gets the totals per project from here, for any
//! interval and also while a running task's time grows.

use std::cmp::Reverse;
use std::collections::HashMap;

use jiff::SignedDuration;
use tracker_domain::ProjectId;

/// One project's time.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct ProjectTotal {
    /// `None` for the tasks without a project.
    pub project: Option<ProjectId>,
    pub duration: SignedDuration,
}

/// Adds up `tasks`, each task's project and time: the projects longest first,
/// among equal times by project ID, then the time without a project.
/// Every project in `tasks` has a total, also one of zero.
pub fn project_totals(
    tasks: impl IntoIterator<Item = (Option<ProjectId>, SignedDuration)>,
) -> Vec<ProjectTotal> {
    let mut durations: HashMap<Option<ProjectId>, SignedDuration> = HashMap::new();
    for (project, duration) in tasks {
        let total = durations.entry(project).or_default();
        *total = total.saturating_add(duration);
    }
    let mut totals: Vec<ProjectTotal> = durations
        .into_iter()
        .map(|(project, duration)| ProjectTotal { project, duration })
        .collect();
    totals.sort_by_key(|total| {
        (
            total.project.is_none(),
            Reverse(total.duration),
            total.project,
        )
    });
    totals
}

#[cfg(test)]
mod tests {
    use proptest::prelude::*;

    use super::*;

    fn project(number: u128) -> ProjectId {
        ProjectId::from_uuid(uuid::Uuid::from_u128(number))
    }

    fn total(project: Option<ProjectId>, seconds: i64) -> ProjectTotal {
        ProjectTotal {
            project,
            duration: SignedDuration::from_secs(seconds),
        }
    }

    #[test]
    fn projects_come_longest_first_and_no_project_last() {
        let tasks = [
            (None, 100),
            (Some(project(3)), 0),
            (Some(project(2)), 60),
            (Some(project(1)), 60),
            (Some(project(4)), 50),
            (Some(project(4)), 40),
        ]
        .map(|(project, seconds)| (project, SignedDuration::from_secs(seconds)));
        assert_eq!(
            project_totals(tasks),
            [
                total(Some(project(4)), 90),
                total(Some(project(1)), 60),
                total(Some(project(2)), 60),
                total(Some(project(3)), 0),
                total(None, 100),
            ]
        );
    }

    proptest! {
        /// Few projects and many tasks, so most projects get several tasks.
        #[test]
        fn each_task_counts_once_for_its_own_project_in_order(
            tasks in prop::collection::vec(
                (prop::option::of(1..5_u128), 0..100_000_000_000_i64), 0..30,
            )
        ) {
            let tasks: Vec<_> = tasks
                .into_iter()
                .map(|(number, micros)| (number.map(project), SignedDuration::from_micros(micros)))
                .collect();
            let totals = project_totals(tasks.clone());
            let in_order = totals
                .is_sorted_by_key(|total| (total.project.is_none(), Reverse(total.duration)));
            prop_assert!(in_order);
            for number in [None, Some(1), Some(2), Some(3), Some(4)] {
                let id = number.map(project);
                let expected: SignedDuration = tasks
                    .iter()
                    .filter(|(project, _)| *project == id)
                    .map(|(_, duration)| *duration)
                    .sum();
                let found: Vec<_> = totals
                    .iter()
                    .filter(|total| total.project == id)
                    .map(|total| total.duration)
                    .collect();
                let named = tasks.iter().any(|(project, _)| *project == id);
                let wanted = if named { vec![expected] } else { vec![] };
                prop_assert_eq!(found, wanted);
            }
        }
    }
}
