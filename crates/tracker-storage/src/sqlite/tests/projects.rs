// Project persistence tests.

use tracker_domain::{Project, ProjectId, ProjectName};

use super::*;

fn project_id(tag: u32) -> ProjectId {
    ProjectId::from_uuid(uuid::Uuid::from_u128(u128::from(tag)))
}

fn name(raw: &str) -> ProjectName {
    ProjectName::new(raw).unwrap()
}

fn project(tag: u32, raw: &str) -> Project {
    Project::create(project_id(tag), name(raw), at(100))
}

fn archived_project(tag: u32, raw: &str) -> Project {
    Project::rehydrate(project_id(tag), name(raw), true, at(100), at(200)).unwrap()
}

#[test]
fn projects_are_read_back_in_identifier_order_with_archived_ones() {
    let repository = repo();
    let port: &dyn TrackerRepository = &repository;
    port.create_project(&project(2, "Globex")).unwrap();
    port.create_project(&archived_project(1, "Initech"))
        .unwrap();

    assert_eq!(
        port.projects().unwrap(),
        vec![archived_project(1, "Initech"), project(2, "Globex")]
    );
}

#[test]
fn a_name_that_differs_only_in_case_is_taken_even_by_an_archived_project() {
    let repository = repo();
    let port: &dyn TrackerRepository = &repository;
    port.create_project(&archived_project(1, "Café")).unwrap();
    port.create_project(&project(2, "Globex")).unwrap();

    let taken = RepositoryError::ProjectNameTaken { id: project_id(1) };
    assert_eq!(port.create_project(&project(3, "CAFÉ")), Err(taken.clone()));
    assert_eq!(
        port.compare_and_rename_project(project_id(2), &name("Globex"), name("café"), at(300)),
        Err(taken)
    );
    assert_eq!(
        repository.projects().unwrap(),
        vec![archived_project(1, "Café"), project(2, "Globex")]
    );
}

#[test]
fn a_reviewed_rename_is_stored_with_a_canonical_timestamp() {
    let repository = repo();
    repository.create_project(&project(1, "Globex")).unwrap();
    repository.create_project(&project(2, "Initech")).unwrap();

    // Changing only the case must not collide with the project itself.
    let renamed = repository
        .compare_and_rename_project(
            project_id(1),
            &name("Globex"),
            name("GLOBEX"),
            DateTime::from_timestamp(300, 1_234).unwrap(),
        )
        .unwrap();

    assert_eq!(renamed.name(), &name("GLOBEX"));
    assert_eq!(
        renamed.updated_at(),
        DateTime::from_timestamp(300, 1_000).unwrap()
    );
    assert_eq!(
        repository.projects().unwrap(),
        vec![renamed.clone(), project(2, "Initech")]
    );
    assert_eq!(
        repository
            .compare_and_rename_project(project_id(1), &name("GLOBEX"), name("GLOBEX"), at(400))
            .unwrap(),
        renamed,
        "the current name changes nothing"
    );
}

#[test]
fn stale_and_missing_projects_are_not_renamed() {
    let repository = repo();
    let port: &dyn TrackerRepository = &repository;
    port.create_project(&project(1, "Globex")).unwrap();

    for expected in ["Initech", "globex"] {
        assert_eq!(
            port.compare_and_rename_project(project_id(1), &name(expected), name("New"), at(300)),
            Err(RepositoryError::ProjectChanged { id: project_id(1) })
        );
    }
    assert_eq!(
        port.compare_and_rename_project(project_id(2), &name("Globex"), name("New"), at(300)),
        Err(RepositoryError::ProjectNotFound { id: project_id(2) })
    );
    assert_eq!(repository.projects().unwrap(), vec![project(1, "Globex")]);
}

#[test]
fn a_second_connection_sees_the_name_that_the_first_one_took() {
    let temp = tempfile::tempdir().unwrap();
    let first = file_repo(&temp);
    let second = file_repo(&temp);
    first.create_project(&project(1, "Globex")).unwrap();

    assert!(matches!(
        second.create_project(&project(2, "globex")),
        Err(StorageError::ProjectNameTaken { id }) if id == project_id(1)
    ));
}

#[test]
fn stored_values_that_break_the_rules_are_rejected() {
    let id = project_id(1).to_string();
    for (id, stored, updated, message) in [
        ("1", "Globex", 100, "stored identifier is invalid"),
        (
            &id,
            " Globex\u{7}",
            100,
            "stored data is invalid: project name",
        ),
        (
            &id,
            "Globex",
            99,
            "stored data is invalid: project timestamps",
        ),
    ] {
        let repository = repo();
        let connection = repository.connection();
        connection
            .pragma_update(None, "ignore_check_constraints", true)
            .unwrap();
        connection
            .execute(
                "INSERT INTO projects VALUES (?1, ?2, 0, 100, ?3)",
                rusqlite::params![id, stored, updated],
            )
            .unwrap();
        let error = repository.projects().unwrap_err().to_string();
        assert!(error.starts_with(message), "{error}");
    }
}
