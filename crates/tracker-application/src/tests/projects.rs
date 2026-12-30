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
    assert_eq!(application.projects(), std::slice::from_ref(&created));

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
    assert_eq!(application.projects(), [renamed]);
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
    assert_eq!(application.projects(), [project]);
}

#[test]
fn a_refused_project_write_shows_the_projects_another_client_changed() {
    let repository = MemoryRepository::default();
    let mut application = TrackerApplication::load(repository.clone()).unwrap();
    let project = application.create_project(name("Globex"), at(10)).unwrap();
    let mut other = TrackerApplication::load(repository.clone()).unwrap();

    let renamed = other
        .rename_project(project.id(), &name("Globex"), name("Initech"), at(20))
        .unwrap();
    application
        .rename_project(project.id(), &name("Globex"), name("Umbrella"), at(30))
        .unwrap_err();
    assert_eq!(application.projects(), std::slice::from_ref(&renamed));

    let acme = other.create_project(name("Acme"), at(40)).unwrap();
    repository.fail_next_write(RepositoryError::ProjectNameTaken { id: acme.id() }, None);
    application
        .create_project(name("acme"), at(50))
        .unwrap_err();
    assert_eq!(application.projects(), other.projects());
    assert_eq!(application.projects().len(), 2);
}

#[test]
fn each_read_that_returns_tasks_replaces_the_projects_from_the_same_snapshot() {
    let project = |tag: u128, raw: &str| {
        Project::rehydrate(
            format!("00000000-0000-7000-8000-{tag:012}")
                .parse()
                .unwrap(),
            name(raw),
            tag == 1,
            at(1),
            at(1),
        )
        .unwrap()
    };
    let repository = MemoryRepository::default();
    repository.0.borrow_mut().projects = vec![project(2, "Globex"), project(1, "Initech")];
    let mut application = TrackerApplication::load(repository.clone()).unwrap();
    assert_eq!(
        application.projects(),
        [project(1, "Initech"), project(2, "Globex")]
    );

    type Read = dyn Fn(&mut TrackerApplication<MemoryRepository>);
    let reads: [&Read; 3] = [
        &|application| application.refresh_task_list().unwrap(),
        &|application| {
            application
                .task_list_report_totals(at(0), at(10), at(10))
                .unwrap();
        },
        &|application| {
            application.worklogs_in_range(at(0), at(10)).unwrap();
        },
    ];
    for (tag, read) in (3..).zip(reads) {
        repository
            .0
            .borrow_mut()
            .projects
            .push(project(tag, &format!("Project {tag}")));
        read(&mut application);
        let mut stored = repository.0.borrow().projects.clone();
        stored.sort_by_key(Project::id);
        assert_eq!(application.projects(), stored);
    }

    repository.0.borrow_mut().fail_reads = true;
    assert!(application.refresh_task_list().is_err());
    assert_eq!(application.projects().len(), 5);
}

fn task_name(raw: &str) -> TaskName {
    TaskName::new(raw).unwrap()
}

/// An application with an active project "Globex" and an archived one.
fn with_projects() -> (
    MemoryRepository,
    TrackerApplication<MemoryRepository>,
    ProjectId,
    ProjectId,
) {
    let repository = MemoryRepository::default();
    let mut application = TrackerApplication::load(repository.clone()).unwrap();
    let globex = application.create_project(name("Globex"), at(1)).unwrap();
    let initech =
        Project::rehydrate(ProjectId::generate(), name("Initech"), true, at(1), at(2)).unwrap();
    repository.0.borrow_mut().projects.push(initech.clone());
    (repository, application, globex.id(), initech.id())
}

#[test]
fn a_task_is_created_in_a_project_or_in_none() {
    let (_, mut application, globex, _) = with_projects();

    let in_project = application
        .create_task_in_project(task_name("Code review"), Some(globex), at_nanos(10, 1_234))
        .unwrap();
    let without = application
        .create_task_in_project(task_name("Write docs"), None, at(20))
        .unwrap();

    assert_eq!(in_project.project_id(), Some(globex));
    assert_eq!(in_project.created_at(), at_nanos(10, 1_000));
    assert_eq!(without.project_id(), None);
    assert_eq!(application.task(in_project.id()), Some(&in_project));
    assert_eq!(application.task(without.id()), Some(&without));
}

#[test]
fn a_task_in_a_missing_or_archived_project_is_not_created() {
    let (_, mut application, _, initech) = with_projects();
    let missing = ProjectId::generate();

    assert_eq!(
        application.create_task_in_project(task_name("Plan"), Some(missing), at(10)),
        Err(ApplicationError::Repository(
            RepositoryError::ProjectNotFound { id: missing }
        ))
    );
    assert_eq!(
        application.create_task_in_project(task_name("Plan"), Some(initech), at(10)),
        Err(ApplicationError::Repository(
            RepositoryError::ProjectArchived { id: initech }
        ))
    );
    assert!(application.tasks(TaskOrdering::default()).is_empty());
}

#[test]
fn a_move_is_adopted_with_a_canonical_timestamp() {
    let (_, mut application, globex, _) = with_projects();
    let task = application
        .create_task(task_name("Code review"), at(10))
        .unwrap();

    let moved = application
        .move_task_to_project(task.id(), None, Some(globex), at_nanos(20, 5_678))
        .unwrap();

    assert_eq!(moved.project_id(), Some(globex));
    assert_eq!(moved.updated_at(), at_nanos(20, 5_000));
    assert_eq!(application.task(task.id()), Some(&moved));
}

#[test]
fn a_stale_move_fails_and_shows_the_stored_project() {
    let (repository, mut application, globex, initech) = with_projects();
    let task = application
        .create_task(task_name("Code review"), at(10))
        .unwrap();
    // Another client moved the task in the meantime.
    repository
        .compare_and_move_task_to_project(task.id(), None, Some(globex), at(15))
        .unwrap();

    assert_eq!(
        application.move_task_to_project(task.id(), None, None, at(20)),
        Err(ApplicationError::Repository(RepositoryError::TaskChanged {
            id: task.id()
        }))
    );
    assert_eq!(
        application.task(task.id()).unwrap().project_id(),
        Some(globex),
        "the failure refreshes the task list"
    );
    assert_eq!(
        application.move_task_to_project(task.id(), Some(globex), Some(initech), at(20)),
        Err(ApplicationError::Repository(
            RepositoryError::ProjectArchived { id: initech }
        ))
    );
    assert_eq!(
        application.task(task.id()).unwrap().project_id(),
        Some(globex)
    );
}

#[test]
fn moving_to_the_current_archived_project_changes_nothing() {
    let (repository, mut application, globex, _) = with_projects();
    let task = application
        .create_task_in_project(task_name("Code review"), Some(globex), at(10))
        .unwrap();
    let archived = Project::rehydrate(globex, name("Globex"), true, at(1), at(15)).unwrap();
    repository.0.borrow_mut().projects = vec![archived];

    assert_eq!(
        application.move_task_to_project(task.id(), Some(globex), Some(globex), at(20)),
        Ok(task)
    );
}

#[test]
fn a_search_finds_tasks_through_their_project_unless_one_is_picked() {
    let (_, mut application, globex, _) = with_projects();
    let acme = application
        .create_project(name("Acme"), at(2))
        .unwrap()
        .id();
    let mut create = |task: &str, project, seconds| {
        application
            .create_task_in_project(task_name(task), project, at(seconds))
            .unwrap()
            .id()
    };
    let review = create("Code review", Some(globex), 10);
    let mail = create("Mail", Some(globex), 40);
    let acme_review = create("Code review", Some(acme), 20);
    let globe = create("Globe drawing", None, 5);
    let search = |query| application.search_active_tasks(query, SearchedProject::Any);

    // The name match comes first although it is the oldest task.
    assert_eq!(search("glo"), [globe, mail, review]);
    assert_eq!(search("code glo"), [review]);
    assert_eq!(search("code"), [acme_review, review]);

    let search_in =
        |project, query| application.search_active_tasks(query, SearchedProject::Only(project));
    assert_eq!(search_in(Some(globex), "code"), [review]);
    assert_eq!(search_in(Some(globex), ""), [mail, review]);
    assert_eq!(search_in(Some(globex), "code glo"), []);
    assert_eq!(search_in(None, ""), [globe]);
}

#[test]
fn move_candidates_found_through_their_project_follow_the_names_without_the_source() {
    let (_, mut application, globex, _) = with_projects();
    let mut create = |task: &str, project, seconds| {
        application
            .create_task_in_project(task_name(task), project, at(seconds))
            .unwrap()
            .id()
    };
    let source = create("Code review", Some(globex), 50);
    let mail = create("Mail", Some(globex), 40);
    let notes = create("Release notes", Some(globex), 10);
    let globe = create("Globe drawing", None, 5);
    let done = create("Old mail", Some(globex), 6);
    application.archive_task(done, at(60)).unwrap();
    let items = application.tasks(TaskOrdering::RecentlyWorked);
    let found = |query| {
        move_candidates_for_tasks(&items, application.projects(), source, query)
            .into_iter()
            .map(|candidate| candidate.id)
            .collect::<Vec<_>>()
    };

    // The name match comes first although it is the oldest task.
    assert_eq!(found("glo"), [globe, mail, notes]);
    assert_eq!(found("code glo"), []);
    assert_eq!(found(""), [mail, notes, globe]);
}
