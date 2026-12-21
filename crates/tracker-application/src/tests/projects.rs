use super::*;

fn name(raw: &str) -> ProjectName {
    ProjectName::new(raw).unwrap()
}

#[test]
fn projects_are_created_renamed_and_listed_with_canonical_timestamps() {
    let mut application = TrackerApplication::load(MemoryRepository::default()).unwrap();

    let created = application
        .create_project(name("Globex"), at_nanos(10, 1_234))
        .unwrap();
    assert_eq!(created.name(), &name("Globex"));
    assert_eq!(created.created_at(), at_nanos(10, 1_000));
    assert_eq!(application.projects().unwrap(), vec![created.clone()]);

    let renamed = application
        .rename_project(
            created.id(),
            &name("Globex"),
            name("Initech"),
            at_nanos(20, 5_678),
        )
        .unwrap();
    assert_eq!(renamed.id(), created.id());
    assert_eq!(renamed.name(), &name("Initech"));
    assert_eq!(renamed.updated_at(), at_nanos(20, 5_000));
    assert_eq!(application.projects().unwrap(), vec![renamed]);
}

#[test]
fn repository_failures_reach_the_caller_unchanged() {
    let repository = MemoryRepository::default();
    let mut application = TrackerApplication::load(repository.clone()).unwrap();
    let project = application.create_project(name("Globex"), at(10)).unwrap();

    let taken = RepositoryError::ProjectNameTaken { id: project.id() };
    repository.fail_next_write(taken.clone(), None);
    assert_eq!(
        application.create_project(name("globex"), at(20)),
        Err(ApplicationError::Repository(taken))
    );
    assert_eq!(
        application.rename_project(project.id(), &name("Old"), name("New"), at(20)),
        Err(ApplicationError::Repository(
            RepositoryError::ProjectChanged { id: project.id() }
        ))
    );
    assert_eq!(application.projects().unwrap(), vec![project]);
    repository.0.borrow_mut().fail_reads = true;
    assert!(application.projects().is_err());
}
