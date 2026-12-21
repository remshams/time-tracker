//! Project reads and writes.

use chrono::{DateTime, Utc};
use rusqlite::{Connection, Transaction, TransactionBehavior};
use tracker_application::timestamps::canonical_timestamp;
use tracker_domain::{Project, ProjectId, ProjectName};

use super::SqliteRepository;
use super::mapping::{project_from_row, timestamp_to_us};
use crate::{StorageError, error};

/// Selects the columns that `project_from_row` reads. A macro, because
/// `concat!` accepts only literals.
macro_rules! project_select {
    () => {
        "SELECT id, name, archived, created_at_us, updated_at_us FROM projects"
    };
}

fn projects_on(conn: &Connection) -> Result<Vec<Project>, StorageError> {
    let mut statement = conn.prepare(concat!(project_select!(), " ORDER BY id"))?;
    statement.query_and_then([], project_from_row)?.collect()
}

/// Rejects a name that a project other than `id` already has, ignoring case.
fn ensure_name_is_free(
    projects: &[Project],
    id: ProjectId,
    name: &ProjectName,
) -> Result<(), StorageError> {
    match projects
        .iter()
        .find(|project| project.id() != id && project.name().matches(name))
    {
        Some(project) => Err(StorageError::ProjectNameTaken { id: project.id() }),
        None => Ok(()),
    }
}

/// Rejects a project that is missing or doesn't take tasks, so no task is
/// created in it or moved into it.
pub(crate) fn ensure_project_takes_tasks(
    conn: &Connection,
    id: ProjectId,
) -> Result<(), StorageError> {
    let project = conn
        .prepare(concat!(project_select!(), " WHERE id = ?1"))?
        .query_and_then([id.to_string()], project_from_row)?
        .next()
        .transpose()?
        .ok_or(StorageError::ProjectNotFound { id })?;
    if project.takes_tasks() {
        Ok(())
    } else {
        Err(StorageError::ProjectArchived { id })
    }
}

impl SqliteRepository {
    /// Reads every project, archived ones included, ordered by identifier.
    pub fn projects(&self) -> Result<Vec<Project>, StorageError> {
        projects_on(&self.conn)
    }

    /// Checks the name and stores the project under one write lock.
    pub fn create_project(&self, project: &Project) -> Result<(), StorageError> {
        let transaction = Transaction::new_unchecked(&self.conn, TransactionBehavior::Immediate)?;
        ensure_name_is_free(&projects_on(&transaction)?, project.id(), project.name())?;
        transaction
            .execute(
                "INSERT INTO projects (id, name, archived, created_at_us, updated_at_us)
                 VALUES (?1, ?2, ?3, ?4, ?5)",
                rusqlite::params![
                    project.id().to_string(),
                    project.name().as_str(),
                    project.is_archived(),
                    timestamp_to_us(project.created_at()),
                    timestamp_to_us(project.updated_at()),
                ],
            )
            .map_err(error::classify_write_error)?;
        transaction.commit()?;
        Ok(())
    }

    /// Checks the reviewed name and the new name and renames under one write
    /// lock. The current name leaves the row unchanged.
    pub fn compare_and_rename_project(
        &self,
        id: ProjectId,
        expected_name: &ProjectName,
        name: ProjectName,
        occurred_at: DateTime<Utc>,
    ) -> Result<Project, StorageError> {
        let transaction = Transaction::new_unchecked(&self.conn, TransactionBehavior::Immediate)?;
        let projects = projects_on(&transaction)?;
        let mut project = projects
            .iter()
            .find(|project| project.id() == id)
            .cloned()
            .ok_or(StorageError::ProjectNotFound { id })?;
        if project.name() != expected_name {
            return Err(StorageError::ProjectChanged { id });
        }
        ensure_name_is_free(&projects, id, &name)?;
        if project.rename(name, canonical_timestamp(occurred_at)) {
            transaction
                .execute(
                    "UPDATE projects SET name = ?1, updated_at_us = ?2 WHERE id = ?3",
                    rusqlite::params![
                        project.name().as_str(),
                        timestamp_to_us(project.updated_at()),
                        id.to_string(),
                    ],
                )
                .map_err(error::classify_write_error)?;
        }
        transaction.commit()?;
        Ok(project)
    }
}
