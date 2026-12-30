//! Task-name matching and ordering shared by clients.

use std::cmp::Reverse;

use jiff::Timestamp;
use tracker_domain::{Task, TaskName};

use crate::task_query::starts_word;

/// Selects the items whose task name matches the query. Names equal to the query come first, then
/// all other matches. Each group sorts by recent activity, then creation time, then task identity.
/// An empty query selects every item.
///
/// There is no score for how well a name matches, because a task used long ago could then come
/// before one used today. Only an equal name says which task the user means.
///
/// `task_activity` returns an item's task and the start of its latest worklog.
pub fn search_tasks<T>(
    items: impl IntoIterator<Item = T>,
    query: &str,
    task_activity: impl Fn(&T) -> (&Task, Option<Timestamp>),
) -> Vec<T> {
    let typed_name = TaskName::new(query).ok();
    let equals_query = |task: &Task| {
        typed_name
            .as_ref()
            .is_some_and(|typed| task.name().matches(typed))
    };
    let mut matches = items
        .into_iter()
        .filter(|item| {
            let (task, _) = task_activity(item);
            // Spaces around the query, or letters such as `ß`, can keep an equal name from matching
            // fuzzily.
            equals_query(task) || fuzzy_match(task.name().as_str(), query)
        })
        .collect::<Vec<_>>();
    matches.sort_by_cached_key(|item| {
        let (task, latest_work_start) = task_activity(item);
        (
            Reverse(equals_query(task)),
            Reverse(latest_work_start.max(Some(task.updated_at()))),
            Reverse(task.created_at()),
            task.id(),
        )
    });
    matches
}

/// Whether the words of `query` find the task through its project's name: at
/// least one starts a word of `project`, and the task's name contains the others.
pub(crate) fn matches_through_project(query: &str, task: &str, project: &str) -> bool {
    let task = task.to_lowercase();
    let (in_project, others): (Vec<&str>, Vec<&str>) = query
        .split_whitespace()
        .partition(|word| starts_word(project, word));
    !in_project.is_empty()
        && others
            .iter()
            .all(|word| task.contains(&word.to_lowercase()))
}

/// Matches ordered, possibly non-adjacent characters without case distinctions.
fn fuzzy_match(name: &str, query: &str) -> bool {
    let mut name = name.chars().flat_map(char::to_lowercase);
    query
        .chars()
        .flat_map(char::to_lowercase)
        .all(|wanted| name.by_ref().any(|character| character == wanted))
}

#[cfg(test)]
mod tests {
    use proptest::prelude::*;
    use tracker_domain::TaskId;

    use super::*;

    fn task(id: u128, name: &str, created: i64, updated: i64) -> Task {
        let at = |seconds| Timestamp::from_second(seconds).unwrap();
        Task::rehydrate(
            TaskId::from_uuid(uuid::Uuid::from_u128(id)),
            TaskName::new(name).unwrap(),
            false,
            None,
            at(created),
            at(updated),
        )
        .unwrap()
    }

    fn search<'a>(tasks: &'a [Task], query: &str) -> Vec<&'a str> {
        search_tasks(tasks, query, |task| (*task, None))
            .into_iter()
            .map(|task| task.name().as_str())
            .collect()
    }

    #[test]
    fn an_equal_name_comes_before_more_recent_matches() {
        let tasks = [
            task(1, "Review", 0, 100),
            task(2, "Review notes", 0, 200),
            task(3, "Design review", 0, 300),
        ];
        assert_eq!(
            search(&tasks, "review"),
            ["Review", "Design review", "Review notes"]
        );
        // The spaces are part of the fuzzy query, so only the equal name still matches.
        assert_eq!(search(&tasks, " REVIEW "), ["Review"]);
        assert_eq!(
            search(&tasks, "revie"),
            ["Design review", "Review notes", "Review"]
        );
    }

    #[test]
    fn a_project_finds_its_tasks_together_with_words_of_their_names() {
        assert!(matches_through_project("glo", "Code review", "Globex"));
        assert!(matches_through_project("code GLO", "Code review", "Globex"));
        assert!(!matches_through_project(
            "mail glo",
            "Code review",
            "Globex"
        ));
        assert!(!matches_through_project(
            "review code",
            "Code review",
            "Globex"
        ));
        assert!(!matches_through_project("lobex", "Code review", "Globex"));
        assert!(!matches_through_project("", "Code review", "Globex"));
    }

    proptest! {
        /// Few letters and short names, so equal names and partial matches both occur often.
        #[test]
        fn equal_names_come_first_and_the_rest_keeps_the_activity_order(
            tasks in prop::collection::vec(
                ("[abAB]{1,3}", 0..3_i64, 0..3_i64, prop::option::of(0..6_i64)), 0..12,
            ),
            typed in "[abAB]{0,3}",
            padding in " {0,2}",
        ) {
            let tasks: Vec<_> = tasks
                .iter()
                .enumerate()
                .map(|(id, (name, created, idle, worked))| {
                    let worked = worked.map(|second| Timestamp::from_second(second).unwrap());
                    (task(id as u128, name, *created, created + idle), worked)
                })
                .collect();
            let query = format!("{padding}{typed}{padding}");
            let mut by_activity: Vec<_> = tasks.iter().collect();
            by_activity.sort_by_key(|(task, worked)| {
                let activity = worked.map_or(task.updated_at(), |at| at.max(task.updated_at()));
                (Reverse(activity), Reverse(task.created_at()), task.id())
            });
            let (mut expected, others): (Vec<_>, Vec<_>) = by_activity
                .into_iter()
                .partition(|(task, _)| task.name().as_str().eq_ignore_ascii_case(&typed));
            expected.extend(
                others.into_iter().filter(|(task, _)| fuzzy_match(task.name().as_str(), &query)),
            );
            let found = search_tasks(&tasks, &query, |(task, worked)| (task, *worked));
            prop_assert_eq!(found, expected);
        }
    }

    #[test]
    fn matching_respects_character_order_and_unicode_lowercase_expansion() {
        assert!(fuzzy_match("Build release", "BRe"));
        assert!(!fuzzy_match("Build release", "rB"));
        assert!(!fuzzy_match("Build release", "BZe"));
        assert!(fuzzy_match("", ""));
        assert!(!fuzzy_match("", "a"));
        assert!(!fuzzy_match("a", "aa"));
        assert!(fuzzy_match("İssue", "i\u{307}s"));
        assert!(fuzzy_match("i\u{307}ssue", "İs"));
    }
}
