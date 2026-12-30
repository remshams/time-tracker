//! Reads a project out of the text typed to find or create a task.
//!
//! `code #glo` and `#glo code` both mean the task text "code" in the project
//! Globex. The clients share these rules, so the same text means the same
//! everywhere.
//!
//! A word matches only at the start of a project's word. Matching any letters,
//! as the task search does, would let `#ace` pick Acme and put a new task into
//! the wrong project. The text is read here and not by the search request, so
//! the project never lags behind the typing and stays known when a search fails.

use tracker_domain::{ProjectId, ProjectName};

/// The name that stands for the tasks without a project, as the clients show it.
const NO_PROJECT: &str = "No project";

/// A typed text, split into the task's part and the project's.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct TaskQuery {
    /// The text without the project, trimmed.
    pub task_name: String,
    /// `None` when the text names no project.
    pub project: Option<ProjectQuery>,
}

/// The project part of a [`TaskQuery`].
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ProjectQuery {
    /// The words after the `#` as typed, or empty right after the `#`.
    pub text: String,
    /// The projects the text can mean, best first.
    /// The first one is picked, unless `text` is still empty and `matches`
    /// lists all. Empty when `text` names a new project.
    pub matches: Vec<ProjectMatch>,
}

/// A project that the text after the `#` can mean.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ProjectMatch {
    /// `None` is no project.
    pub project: Option<ProjectId>,
    /// The typed text with this project's whole name, which picks it for the
    /// same task.
    pub text: String,
}

/// Splits `text` at the first word that starts with `#`.
///
/// The project takes as many of the following words as a project matches, and
/// the rest belongs to the task. If none matches, it takes all of them. Every
/// typed word must start a word of the project's name. An equal name comes
/// first, then names that start with the text, then the others, and equals
/// keep the order of `projects`. The start of "No project" matches too, after
/// all projects unless its whole name is typed.
///
/// `#123` stays part of the task's text, because it usually names an issue,
/// unless the words after the `#` are a project's whole name. Without any
/// project, every `#` does.
pub fn read_task_query(text: &str, projects: &[(ProjectId, ProjectName)]) -> TaskQuery {
    let words: Vec<&str> = text.split_whitespace().collect();
    let found = if projects.is_empty() {
        None
    } else {
        words
            .iter()
            .enumerate()
            .filter_map(|(mark, word)| Some((mark, word.strip_prefix('#')?)))
            .find_map(|(mark, first)| {
                let mut after: Vec<&str> = words[mark + 1..].to_vec();
                if !first.is_empty() {
                    after.insert(0, first);
                }
                let (taken, matches) = match_longest(&after, projects);
                let typed = after[..taken].join(" ");
                // An equal name is always the first match.
                let is_whole_name = matches
                    .first()
                    .is_some_and(|(_, name)| same_name(name, &typed));
                if first.starts_with(char::is_numeric) && !is_whole_name {
                    return None;
                }
                let (before, rest) = (&words[..mark], &after[taken..]);
                let matches = matches
                    .into_iter()
                    .map(|(project, name)| ProjectMatch {
                        project,
                        text: [before, &[&format!("#{name}")], rest].concat().join(" "),
                    })
                    .collect();
                Some(TaskQuery {
                    task_name: [before, rest].concat().join(" "),
                    project: Some(ProjectQuery {
                        text: typed,
                        matches,
                    }),
                })
            })
    };
    found.unwrap_or_else(|| TaskQuery {
        task_name: text.trim().to_owned(),
        project: None,
    })
}

/// A project that matches, or `None` for no project, with its name.
type NamedMatch<'a> = (Option<ProjectId>, &'a str);

/// How many of `words` name a project, and which ones they can mean.
fn match_longest<'a>(
    words: &[&str],
    projects: &'a [(ProjectId, ProjectName)],
) -> (usize, Vec<NamedMatch<'a>>) {
    let taken = (1..=words.len())
        .rev()
        .find(|count| !match_projects(&words[..*count], projects).is_empty())
        .unwrap_or(words.len());
    (taken, match_projects(&words[..taken], projects))
}

fn match_projects<'a>(
    words: &[&str],
    projects: &'a [(ProjectId, ProjectName)],
) -> Vec<NamedMatch<'a>> {
    let typed = words.join(" ");
    let mut matches: Vec<(u8, NamedMatch)> = projects
        .iter()
        .map(|(id, name)| (Some(*id), name.as_str()))
        .chain([(None, NO_PROJECT)])
        .filter_map(|(id, name)| {
            let rank = if same_name(name, &typed) {
                0
            } else {
                let starts = name.to_lowercase().starts_with(&typed.to_lowercase());
                // "Project" alone doesn't mean it, so `#Project Alpha` can name a new project.
                match (id, starts) {
                    (None, true) => 3,
                    (Some(_), true) => 1,
                    (Some(_), false) if words.iter().all(|word| starts_word(name, word)) => 2,
                    _ => return None,
                }
            };
            Some((rank, (id, name)))
        })
        .collect();
    matches.sort_by_key(|(rank, _)| *rank);
    matches.into_iter().map(|(_, found)| found).collect()
}

/// Whether both texts are the same project name, as the domain compares them.
fn same_name(one: &str, other: &str) -> bool {
    match (ProjectName::new(one), ProjectName::new(other)) {
        (Ok(one), Ok(other)) => one.matches(&other),
        _ => false,
    }
}

/// Whether `typed` stands in `name` where a word starts, ignoring case. A word
/// also starts after punctuation, so "süd" finds "Nord-Süd".
pub(crate) fn starts_word(name: &str, typed: &str) -> bool {
    let name = name.to_lowercase();
    name.match_indices(&typed.to_lowercase())
        .any(|(at, _)| !name[..at].ends_with(char::is_alphanumeric))
}

#[cfg(test)]
mod tests {
    use proptest::prelude::*;

    use super::*;

    const NAMES: [&str; 6] = [
        "Nordlicht",
        "Northwind shop",
        "Northwind",
        "Support Nord-Ost",
        "Globex",
        "2027 relaunch",
    ];

    fn id(number: usize) -> ProjectId {
        ProjectId::from_uuid(uuid::Uuid::from_u128(number as u128))
    }

    fn projects() -> Vec<(ProjectId, ProjectName)> {
        NAMES
            .iter()
            .enumerate()
            .map(|(number, name)| (id(number), ProjectName::new(name).unwrap()))
            .collect()
    }

    /// The task's text, the project's text and the names it matches.
    fn read(text: &str) -> (String, Option<(String, Vec<&'static str>)>) {
        let query = read_task_query(text, &projects());
        let project = query.project.map(|project| {
            let names = project
                .matches
                .iter()
                .map(|found| {
                    found.project.map_or(NO_PROJECT, |found| {
                        NAMES[(0..NAMES.len()).find(|n| id(*n) == found).unwrap()]
                    })
                })
                .collect();
            (project.text, names)
        });
        (query.task_name, project)
    }

    fn found(
        task: &str,
        project: &str,
        names: &[&'static str],
    ) -> (String, Option<(String, Vec<&'static str>)>) {
        (task.to_owned(), Some((project.to_owned(), names.to_vec())))
    }

    #[test]
    fn a_project_stands_before_or_after_the_task() {
        assert_eq!(read("code #glo"), found("code", "glo", &["Globex"]));
        assert_eq!(read("#GLO code"), found("code", "GLO", &["Globex"]));
        assert_eq!(
            read("fix #northwind sh the cart"),
            found("fix the cart", "northwind sh", &["Northwind shop"])
        );
        assert_eq!(read("# glo code"), found("code", "glo", &["Globex"]));
    }

    #[test]
    fn matches_rank_by_equal_name_then_start_then_later_word() {
        assert_eq!(
            read("#northwind"),
            found("", "northwind", &["Northwind", "Northwind shop"])
        );
        assert_eq!(
            read("#nor").1.unwrap().1,
            [
                "Nordlicht",
                "Northwind shop",
                "Northwind",
                "Support Nord-Ost"
            ]
        );
        assert_eq!(read("#ost"), found("", "ost", &["Support Nord-Ost"]));
        assert_eq!(read("#wind"), found("", "wind", &[]));
    }

    #[test]
    fn no_project_comes_last_unless_its_whole_name_is_typed() {
        assert_eq!(read("#no").1.unwrap().1.last(), Some(&NO_PROJECT));
        let north = [(id(0), ProjectName::new("North projects").unwrap())];
        let matches = |text| {
            read_task_query(text, &north)
                .project
                .map(|project| project.matches.iter().map(|found| found.project).collect())
        };
        assert_eq!(matches("#no"), Some(vec![Some(id(0)), None]));
        assert_eq!(matches("#no project"), Some(vec![None, Some(id(0))]));
    }

    #[test]
    fn a_lone_mark_lists_every_project_and_an_unknown_name_is_new() {
        let (task, project) = read("code #");
        let (text, names) = project.unwrap();
        assert_eq!((task.as_str(), text.as_str()), ("code", ""));
        assert_eq!(names[..6], NAMES);
        assert_eq!(names[6..], [NO_PROJECT]);
        assert_eq!(
            read("notes #iOS App"),
            found("notes", "iOS App", &[]),
            "as typed"
        );
        assert_eq!(
            read("notes #Project Alpha"),
            found("notes", "Project Alpha", &[])
        );
    }

    #[test]
    fn a_number_belongs_to_the_task_unless_it_is_a_whole_project_name() {
        assert_eq!(read(" fix #123 "), ("fix #123".to_owned(), None));
        assert_eq!(read("fix #2027"), ("fix #2027".to_owned(), None));
        assert_eq!(read("fix #123 #glo"), found("fix #123", "glo", &["Globex"]));
        assert_eq!(
            read("fix #2027 relaunch"),
            found("fix", "2027 relaunch", &["2027 relaunch"])
        );
        assert_eq!(read("C# notes"), ("C# notes".to_owned(), None));
    }

    #[test]
    fn letters_that_change_their_length_with_the_case_still_match() {
        let projects = [(id(0), ProjectName::new("Straße").unwrap())];
        for text in ["#STRASSE", "#straße", "#str"] {
            let project = read_task_query(text, &projects).project.unwrap();
            assert_eq!(project.matches[0].project, Some(id(0)), "{text}");
        }
    }

    proptest! {
        #[test]
        fn every_word_belongs_to_the_task_or_the_project(
            words in prop::collection::vec("#?(glo|nor|northwind|shop|2027|relaunch|x)?", 0..6),
        ) {
            let text = words.join(" ");
            let query = read_task_query(&text, &projects());
            let count = |text: &str| text.split(' ').filter(|word| !word.is_empty()).count();
            let letters = |text: &str| text.chars().filter(|c| !c.is_whitespace()).count();
            let project = query.project.as_ref().map_or("", |project| &project.text);
            let mark = usize::from(query.project.is_some());
            prop_assert_eq!(
                letters(&query.task_name) + letters(project) + mark, letters(&text));
            prop_assert!(count(&query.task_name) + count(project) <= count(&text));
        }

        #[test]
        fn the_text_of_a_match_picks_it_for_the_same_task(
            words in prop::collection::vec("#?(glo|no|nor|northwind|shop|2027|relaunch|x)?", 0..6),
        ) {
            let query = read_task_query(&words.join(" "), &projects());
            for found in query.project.map_or(Vec::new(), |project| project.matches) {
                let picked = read_task_query(&found.text, &projects());
                prop_assert_eq!(&picked.task_name, &query.task_name, "{}", &found.text);
                let first = picked.project.and_then(|project| project.matches.first().cloned());
                prop_assert_eq!(first.map(|first| first.project), Some(found.project), "{}", &found.text);
            }
        }

        #[test]
        fn without_a_project_the_text_is_only_trimmed(text in "[#a1 ]{0,8}") {
            let query = read_task_query(&text, &[]);
            prop_assert_eq!(query, TaskQuery { task_name: text.trim().to_owned(), project: None });
        }
    }
}
