//! Stable identifiers for tasks, projects and worklogs.
//!
//! New identifiers are UUIDv7, so sorting by identifier approximates creation
//! order. Parsing accepts any UUID text form; the domain only ever generates
//! v7 values.

use std::fmt;
use std::str::FromStr;

use uuid::Uuid;

macro_rules! id_type {
    ($(#[$doc:meta])* $name:ident) => {
        $(#[$doc])*
        #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, PartialOrd, Ord)]
        pub struct $name(Uuid);

        impl $name {
            /// Generates a new UUIDv7 identifier from the current wall clock.
            pub fn generate() -> Self {
                Self(Uuid::now_v7())
            }

            /// Wraps an existing UUID without checking its version.
            pub fn from_uuid(uuid: Uuid) -> Self {
                Self(uuid)
            }

            /// Returns the wrapped UUID.
            pub fn as_uuid(&self) -> Uuid {
                self.0
            }
        }

        impl FromStr for $name {
            type Err = uuid::Error;

            fn from_str(s: &str) -> Result<Self, Self::Err> {
                Ok(Self(Uuid::parse_str(s)?))
            }
        }

        impl fmt::Display for $name {
            fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
                write!(f, "{}", self.0)
            }
        }
    };
}

id_type!(
    /// The identifier of a reusable task.
    TaskId
);

id_type!(
    /// The identifier of a project.
    ProjectId
);

id_type!(
    /// The identifier of a worklog.
    WorklogId
);

#[cfg(test)]
mod tests {
    use super::*;

    /// `id_type!` writes the same code for every ID type, so checking one covers all.
    #[test]
    fn project_ids_are_v7_and_round_trip_through_uuid_and_text() {
        let id = ProjectId::generate();
        assert_eq!(id.as_uuid().get_version_num(), 7);
        assert_ne!(id, ProjectId::generate());
        assert_eq!(ProjectId::from_uuid(id.as_uuid()), id);
        assert_eq!(id.to_string(), id.as_uuid().to_string());
        assert_eq!(id.to_string().parse::<ProjectId>(), Ok(id));
        assert!("not-a-uuid".parse::<ProjectId>().is_err());
    }

    #[test]
    fn ids_order_by_their_uuid_bytes() {
        let low: TaskId = "00000000-0000-7000-8000-000000000001".parse().unwrap();
        let high: TaskId = "00000000-0000-7000-8000-000000000002".parse().unwrap();
        assert!(low < high);
    }
}
