// Tests for creating tasks in projects and moving tasks between projects.

use tracker_domain::{InactivityPeriod, Project, ProjectId, ProjectName};

use super::*;

fn project_id(tag: u32) -> ProjectId {
    ProjectId::from_uuid(uuid::Uuid::from_u128(u128::from(tag)))
}

fn project(tag: u32, name: &str) -> Project {
    Project::create(project_id(tag), ProjectName::new(name).unwrap(), at(10))
}

fn archived_project(tag: u32, name: &str) -> Project {
    Project::rehydrate(
        project_id(tag),
        ProjectName::new(name).unwrap(),
        true,
        at(10),
        at(20),
    )
    .unwrap()
}

fn task_in(tag: u32, name: &str, project: Option<ProjectId>) -> Task {
    Task::create_in_project(task_id(tag), TaskName::new(name).unwrap(), project, at(100))
}

/// A repository with an active project 1, an archived project 2 and task 1
/// in project 1.
fn seeded() -> SqliteRepository {
    let repository = repo();
    repository.create_project(&project(1, "Globex")).unwrap();
    repository
        .create_project(&archived_project(2, "Initech"))
        .unwrap();
    repository
        .create_task(task_in(1, "Code review", Some(project_id(1))))
        .unwrap();
    repository
}

fn project_of(repository: &SqliteRepository, tag: u32) -> Option<ProjectId> {
    repository
        .find_task(task_id(tag))
        .unwrap()
        .unwrap()
        .project_id()
}

#[test]
fn every_task_read_returns_the_stored_project() {
    let repository = seeded();
    repository
        .create_task(task_in(2, "Write docs", None))
        .unwrap();
    let worklog = Worklog::new(worklog_id(1), task_id(1), at(200), Some(at(300))).unwrap();
    repository.insert_worklog(&worklog).unwrap();
    let projects = |tasks: Vec<&Task>| {
        tasks
            .iter()
            .map(|task| task.project_id())
            .collect::<Vec<_>>()
    };

    assert_eq!(project_of(&repository, 1), Some(project_id(1)));
    assert_eq!(project_of(&repository, 2), None);
    let items = repository.list_task_items().unwrap();
    assert_eq!(
        projects(items.iter().map(|item| &item.task).collect()),
        vec![Some(project_id(1)), None]
    );
    let item = TrackerRepository::load_task_item(&repository, task_id(1)).unwrap();
    assert_eq!(item.unwrap().task.project_id(), Some(project_id(1)));
    let tasks = repository.list_tasks().unwrap();
    assert_eq!(
        projects(tasks.iter().collect()),
        vec![Some(project_id(1)), None]
    );
    let range = repository.worklogs_in_range(at(0), at(1_000)).unwrap();
    assert_eq!(range[0].task.project_id(), Some(project_id(1)));
    let report = repository.report_read(at(0), at(1_000), at(1_000)).unwrap();
    assert_eq!(report.rows[0].task.project_id(), Some(project_id(1)));
    let inactive = repository
        .preview_inactive_tasks_with_period(at(100_000_000), InactivityPeriod::new(30).unwrap())
        .unwrap();
    assert_eq!(
        projects(inactive.tasks.iter().collect()),
        vec![Some(project_id(1)), None]
    );
}

#[test]
fn a_task_is_created_only_in_an_active_project() {
    let repository = seeded();

    assert_eq!(
        TrackerRepository::create_task(&repository, task_in(2, "Plan", Some(project_id(9)))),
        Err(RepositoryError::ProjectNotFound { id: project_id(9) })
    );
    assert_eq!(
        TrackerRepository::create_task(&repository, task_in(2, "Plan", Some(project_id(2)))),
        Err(RepositoryError::ProjectArchived { id: project_id(2) })
    );
    assert_eq!(repository.find_task(task_id(2)).unwrap(), None);
}

#[test]
fn a_move_sets_changes_and_removes_the_project_with_a_canonical_timestamp() {
    let repository = seeded();
    repository.create_project(&project(3, "Acme")).unwrap();

    let moved = repository
        .compare_and_move_task_to_project(
            task_id(1),
            Some(project_id(1)),
            Some(project_id(3)),
            DateTime::from_timestamp(300, 1_234).unwrap(),
        )
        .unwrap();
    assert_eq!(moved.project_id(), Some(project_id(3)));
    assert_eq!(
        moved.updated_at(),
        DateTime::from_timestamp(300, 1_000).unwrap()
    );
    assert_eq!(repository.find_task(task_id(1)).unwrap(), Some(moved));

    let removed = repository
        .compare_and_move_task_to_project(task_id(1), Some(project_id(3)), None, at(400))
        .unwrap();
    assert_eq!(removed.project_id(), None);
    assert_eq!(repository.find_task(task_id(1)).unwrap(), Some(removed));

    let set = repository
        .compare_and_move_task_to_project(task_id(1), None, Some(project_id(1)), at(500))
        .unwrap();
    assert_eq!(set.project_id(), Some(project_id(1)));
    assert_eq!(set.updated_at(), at(500));
}

#[test]
fn a_running_or_archived_task_moves_with_its_worklogs_unchanged() {
    let repository = seeded();
    repository.create_project(&project(3, "Acme")).unwrap();
    repository
        .create_task(task_in(2, "Old work", Some(project_id(1))))
        .unwrap();
    let done = Worklog::new(worklog_id(1), task_id(1), at(200), Some(at(300))).unwrap();
    let running = Worklog::new(worklog_id(2), task_id(1), at(400), None).unwrap();
    repository.insert_worklog(&done).unwrap();
    repository.insert_worklog(&running).unwrap();
    repository.archive_task(task_id(2), at(150)).unwrap();

    repository
        .compare_and_move_task_to_project(
            task_id(1),
            Some(project_id(1)),
            Some(project_id(3)),
            at(500),
        )
        .unwrap();
    let archived = repository
        .compare_and_move_task_to_project(task_id(2), Some(project_id(1)), None, at(500))
        .unwrap();

    assert!(archived.is_archived());
    assert_eq!(archived.project_id(), None);
    assert_eq!(
        repository.list_worklogs(task_id(1)).unwrap(),
        vec![done, running.clone()]
    );
    assert_eq!(repository.active_worklog().unwrap(), Some(running));
}

#[test]
fn a_stale_or_refused_move_changes_nothing() {
    let repository = seeded();
    let before = repository.find_task(task_id(1)).unwrap();
    let mv = |expected, target| {
        TrackerRepository::compare_and_move_task_to_project(
            &repository,
            task_id(1),
            expected,
            target,
            at(300),
        )
    };

    assert_eq!(
        mv(None, Some(project_id(1))),
        Err(RepositoryError::TaskChanged { id: task_id(1) })
    );
    assert_eq!(
        mv(Some(project_id(2)), None),
        Err(RepositoryError::TaskChanged { id: task_id(1) })
    );
    assert_eq!(
        mv(Some(project_id(2)), Some(project_id(9))),
        Err(RepositoryError::TaskChanged { id: task_id(1) }),
        "a stale move fails as stale before the target is checked"
    );
    assert_eq!(
        mv(Some(project_id(1)), Some(project_id(9))),
        Err(RepositoryError::ProjectNotFound { id: project_id(9) })
    );
    assert_eq!(
        mv(Some(project_id(1)), Some(project_id(2))),
        Err(RepositoryError::ProjectArchived { id: project_id(2) })
    );
    assert_eq!(
        TrackerRepository::compare_and_move_task_to_project(
            &repository,
            task_id(9),
            None,
            None,
            at(300)
        ),
        Err(RepositoryError::TaskNotFound { id: task_id(9) })
    );
    assert_eq!(repository.find_task(task_id(1)).unwrap(), before);
}

#[test]
fn moving_to_the_current_project_changes_nothing_even_when_it_is_archived() {
    let repository = seeded();
    // No use case archives a project yet.
    repository
        .conn
        .execute("UPDATE projects SET archived = 1", [])
        .unwrap();
    let before = repository.find_task(task_id(1)).unwrap().unwrap();

    let unchanged = repository
        .compare_and_move_task_to_project(
            task_id(1),
            Some(project_id(1)),
            Some(project_id(1)),
            at(300),
        )
        .unwrap();

    assert_eq!(unchanged, before);
    assert_eq!(repository.find_task(task_id(1)).unwrap(), Some(before));
}

#[test]
fn other_task_writes_keep_the_project() {
    let repository = seeded();
    let keeps = |task: Task| assert_eq!(task.project_id(), Some(project_id(1)));

    keeps(
        repository
            .rename_task(task_id(1), TaskName::new("Review").unwrap(), at(200))
            .unwrap(),
    );
    keeps(
        repository
            .compare_and_rename_task(
                task_id(1),
                &TaskName::new("Review").unwrap(),
                TaskName::new("Code review").unwrap(),
                at(300),
            )
            .unwrap(),
    );
    keeps(repository.archive_task(task_id(1), at(400)).unwrap());
    keeps(repository.unarchive_task(task_id(1), at(500)).unwrap());
    let archived = repository
        .archive_inactive_tasks_with_period(
            &[task_id(1)],
            at(100_000_000),
            InactivityPeriod::new(30).unwrap(),
        )
        .unwrap();
    keeps(archived.tasks[0].clone());
    keeps(repository.find_task(task_id(1)).unwrap().unwrap());
}
