//! Projects that group tasks.

use chrono::{DateTime, Utc};

use crate::ids::ProjectId;
use crate::task::{TaskName, TaskNameError};

/// The name of a project, which follows the rules of [`TaskName`].
///
/// Equality is exact, so a rename that only changes case is a change. Two
/// projects can't share a name that [`ProjectName::matches`] treats as the
/// same.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ProjectName(TaskName);

/// Why a project name was rejected.
#[derive(Debug, Clone, Copy, PartialEq, Eq, thiserror::Error)]
pub enum ProjectNameError {
    /// The name is empty or only whitespace.
    #[error("project name must not be empty")]
    Empty,
    /// The name contains a C0 or C1 control character.
    #[error("project name must not contain control characters")]
    Control,
    /// The trimmed name is longer than [`TaskName::MAX_LEN`] Unicode scalar
    /// values.
    #[error("project name must be at most 256 characters")]
    TooLong,
}

impl From<TaskNameError> for ProjectNameError {
    fn from(error: TaskNameError) -> Self {
        match error {
            TaskNameError::Empty => Self::Empty,
            TaskNameError::Control => Self::Control,
            TaskNameError::TooLong => Self::TooLong,
        }
    }
}

impl ProjectName {
    /// Validates and trims the given raw name.
    pub fn new(raw: &str) -> Result<Self, ProjectNameError> {
        Ok(Self(TaskName::new(raw)?))
    }

    /// Returns the trimmed name.
    pub fn as_str(&self) -> &str {
        self.0.as_str()
    }

    /// Whether both names are the same when case is ignored.
    pub fn matches(&self, other: &Self) -> bool {
        self.folded().eq(other.folded())
    }

    /// Lowercase alone keeps variants such as `ς` and `ß` apart from their
    /// capitals, so each character is also uppercased.
    fn folded(&self) -> impl Iterator<Item = char> {
        self.as_str()
            .chars()
            .flat_map(char::to_lowercase)
            .flat_map(char::to_uppercase)
    }
}

/// Why a project could not be built from stored values.
#[derive(Debug, Clone, Copy, PartialEq, Eq, thiserror::Error)]
pub enum ProjectError {
    /// `updated_at` precedes `created_at`, which no project history can
    /// produce.
    #[error("project updated_at must not precede created_at")]
    UpdatedBeforeCreated,
}

/// A project that tasks can belong to.
///
/// Projects are archived instead of deleted, so their tasks and time keep
/// their context. Timestamps follow the rules of [`crate::Task`].
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Project {
    id: ProjectId,
    name: ProjectName,
    archived: bool,
    created_at: DateTime<Utc>,
    updated_at: DateTime<Utc>,
}

impl Project {
    /// Returns the stable project identifier.
    pub fn id(&self) -> ProjectId {
        self.id
    }

    /// Returns the project name.
    pub fn name(&self) -> &ProjectName {
        &self.name
    }

    /// Whether the project is archived.
    pub fn is_archived(&self) -> bool {
        self.archived
    }

    /// Whether a task can be created in this project or moved into it. An
    /// archived project keeps its tasks but takes no new ones.
    pub fn takes_tasks(&self) -> bool {
        !self.archived
    }

    /// Returns the project creation timestamp.
    pub fn created_at(&self) -> DateTime<Utc> {
        self.created_at
    }

    /// Returns when the project's metadata last changed.
    pub fn updated_at(&self) -> DateTime<Utc> {
        self.updated_at
    }

    /// Creates a new project that is not archived.
    pub fn create(id: ProjectId, name: ProjectName, created_at: DateTime<Utc>) -> Self {
        Self {
            id,
            name,
            archived: false,
            created_at,
            updated_at: created_at,
        }
    }

    /// Rebuilds a project from stored values.
    pub fn rehydrate(
        id: ProjectId,
        name: ProjectName,
        archived: bool,
        created_at: DateTime<Utc>,
        updated_at: DateTime<Utc>,
    ) -> Result<Self, ProjectError> {
        if updated_at < created_at {
            return Err(ProjectError::UpdatedBeforeCreated);
        }
        Ok(Self {
            id,
            name,
            archived,
            created_at,
            updated_at,
        })
    }

    /// Renames the project and returns whether it changed.
    ///
    /// The current name changes nothing. A real rename advances `updated_at`,
    /// which never moves backward.
    pub fn rename(&mut self, name: ProjectName, occurred_at: DateTime<Utc>) -> bool {
        if name == self.name {
            return false;
        }
        self.name = name;
        self.updated_at = self.updated_at.max(occurred_at);
        true
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn name(raw: &str) -> ProjectName {
        ProjectName::new(raw).unwrap()
    }

    fn at(seconds: i64) -> DateTime<Utc> {
        DateTime::from_timestamp(seconds, 0).unwrap()
    }

    #[test]
    fn names_follow_the_task_name_rules_with_their_own_messages() {
        assert_eq!(name("  Globex  ").as_str(), "Globex");
        assert!(ProjectName::new(&"a".repeat(TaskName::MAX_LEN)).is_ok());
        for (raw, error, message) in [
            (
                " ".to_owned(),
                ProjectNameError::Empty,
                "project name must not be empty",
            ),
            (
                "a\u{1b}b".to_owned(),
                ProjectNameError::Control,
                "project name must not contain control characters",
            ),
            (
                "a".repeat(TaskName::MAX_LEN + 1),
                ProjectNameError::TooLong,
                "project name must be at most 256 characters",
            ),
        ] {
            assert_eq!(ProjectName::new(&raw), Err(error));
            assert_eq!(error.to_string(), message);
        }
    }

    #[test]
    fn matching_ignores_case_beyond_ascii_but_equality_does_not() {
        assert!(name("Globex").matches(&name("gLOBEX")));
        for (one, other) in [
            ("Café", "CAFÉ"),
            ("ς", "Σ"),
            ("ς", "σ"),
            ("ß", "SS"),
            ("ß", "ẞ"),
        ] {
            assert!(name(one).matches(&name(other)), "{one} and {other}");
        }
        assert_ne!(name("Globex"), name("globex"));
        assert!(!name("Globex").matches(&name("Globex 2")));
    }

    #[test]
    fn a_created_project_is_open_and_has_one_timestamp() {
        let id = ProjectId::generate();
        let project = Project::create(id, name("Globex"), at(10));
        assert_eq!(project.id(), id);
        assert_eq!(project.name(), &name("Globex"));
        assert!(!project.is_archived());
        assert!(project.takes_tasks());
        assert_eq!(project.created_at(), at(10));
        assert_eq!(project.updated_at(), at(10));
    }

    #[test]
    fn rehydration_keeps_stored_values_and_rejects_reversed_timestamps() {
        let id = ProjectId::generate();
        let project = Project::rehydrate(id, name("Globex"), true, at(10), at(20)).unwrap();
        assert!(project.is_archived());
        assert!(!project.takes_tasks());
        assert_eq!(
            (project.created_at(), project.updated_at()),
            (at(10), at(20))
        );
        assert!(Project::rehydrate(id, name("Globex"), false, at(10), at(10)).is_ok());
        let error = Project::rehydrate(id, name("Globex"), false, at(10), at(9)).unwrap_err();
        assert_eq!(
            error.to_string(),
            "project updated_at must not precede created_at"
        );
    }

    #[test]
    fn renaming_changes_the_timestamp_only_for_a_new_name_and_never_backward() {
        let mut project = Project::create(ProjectId::generate(), name("Globex"), at(10));
        assert!(!project.rename(name("Globex"), at(20)));
        assert_eq!(project.updated_at(), at(10));
        assert!(project.rename(name("GLOBEX"), at(20)));
        assert_eq!(project.name(), &name("GLOBEX"));
        assert_eq!(project.updated_at(), at(20));
        assert!(project.rename(name("Initech"), at(5)));
        assert_eq!(project.updated_at(), at(20));
        assert_eq!(project.created_at(), at(10));
    }
}
