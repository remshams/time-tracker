//! Projects through the C interface, against a local database and a server.

use std::sync::Arc;
use std::sync::atomic::{AtomicBool, Ordering};

use axum::Json;
use axum::http::StatusCode;
use axum::routing::{get, patch, post};
use tracker_domain::{Project, ProjectId, ProjectName};

use super::*;
use crate::test_support::*;

const AT: &str = "2026-12-23T08:00:00.123456Z";

/// A server on a fixture database and a bridge that uses that database, either
/// directly or through the server.
fn fixture(remote: bool) -> (FixtureServer, Bridge) {
    let server = FixtureServer::start();
    let bridge = if remote {
        server.client()
    } else {
        open_at(&server.database_path()).unwrap()
    };
    (server, bridge)
}

fn text(value: &str) -> CString {
    CString::new(value).unwrap()
}

fn pointer(value: Option<&CString>) -> *const c_char {
    value.map_or(ptr::null(), |value| value.as_ptr())
}

/// The projects the bridge holds in memory, or null before the first read.
fn projects(bridge: &Bridge) -> Value {
    cached_task_list(&bridge.application)["projects"].clone()
}

fn create_project(bridge: &mut Bridge, name: &str) -> Value {
    let (name, at) = (text(name), text(AT));
    // SAFETY: All inputs remain live and this test owns exclusive bridge access.
    response(unsafe { tt_bridge_create_project_at(bridge, name.as_ptr(), at.as_ptr()) })
}

fn new_project(bridge: &mut Bridge, name: &str) -> String {
    let created = create_project(bridge, name);
    created["data"]["project"]["id"]
        .as_str()
        .unwrap_or_else(|| panic!("{created}"))
        .to_owned()
}

/// Stores the archived project "Initech", which the bridge can't create.
fn store_archived_project(server: &FixtureServer) -> String {
    let project = Project::rehydrate(
        ProjectId::generate(),
        ProjectName::new("Initech").unwrap(),
        true,
        at(1),
        at(1),
    )
    .unwrap();
    SqliteRepository::open(server.database_path())
        .unwrap()
        .create_project(&project)
        .unwrap();
    project.id().to_string()
}

fn rename_project(bridge: &mut Bridge, id: &str, expected: &str, name: &str) -> Value {
    let (id, expected, name, at) = (text(id), text(expected), text(name), text(AT));
    // SAFETY: All inputs remain live and this test owns exclusive bridge access.
    response(unsafe {
        tt_bridge_rename_project_with_expected_name_at(
            bridge,
            id.as_ptr(),
            expected.as_ptr(),
            name.as_ptr(),
            at.as_ptr(),
        )
    })
}

fn create_task(bridge: &mut Bridge, name: &str, project: Option<&str>) -> Value {
    let (name, project, at) = (text(name), project.map(text), text(AT));
    // SAFETY: All inputs remain live and this test owns exclusive bridge access.
    response(unsafe {
        tt_bridge_create_task_in_project_at(
            bridge,
            name.as_ptr(),
            pointer(project.as_ref()),
            at.as_ptr(),
        )
    })
}

fn move_task(
    bridge: &mut Bridge,
    task: &str,
    expected: Option<&str>,
    project: Option<&str>,
) -> Value {
    let (task, at) = (text(task), text(AT));
    let (expected, project) = (expected.map(text), project.map(text));
    // SAFETY: All inputs remain live and this test owns exclusive bridge access.
    response(unsafe {
        tt_bridge_move_task_to_project_at(
            bridge,
            task.as_ptr(),
            pointer(expected.as_ref()),
            pointer(project.as_ref()),
            at.as_ptr(),
        )
    })
}

/// The project ID the bridge's task list holds for `task`.
fn listed_project(bridge: &Bridge, task: &str) -> Value {
    test_task_values(&bridge.application)
        .as_array()
        .unwrap()
        .iter()
        .find(|item| item["id"] == task)
        .unwrap()["projectId"]
        .clone()
}

fn first_task(bridge: &Bridge) -> String {
    test_task_values(&bridge.application)[0]["id"]
        .as_str()
        .unwrap()
        .to_owned()
}

fn failure(message: &str, kind: &str) -> Value {
    json!({ "error": message, "kind": kind, "uncertain": false })
}

#[test]
fn projects_are_null_before_a_server_was_read_and_listed_with_the_tasks_after() {
    let server = FixtureServer::start();
    let mut local = open_at(&server.database_path()).unwrap();
    assert_eq!(projects(&local), json!([]));
    let id = new_project(&mut local, "Globex");
    let archived = store_archived_project(&server);

    let mut remote = server.unread_client();
    assert_eq!(projects(&remote), Value::Null);
    for bridge in [&mut local, &mut remote] {
        // SAFETY: This test owns exclusive bridge access.
        let refreshed = response(unsafe { tt_bridge_refresh_resources(bridge) });
        let expected = json!([
            { "id": id, "name": "Globex", "archived": false },
            { "id": archived, "name": "Initech", "archived": true },
        ]);
        assert_eq!(refreshed["data"]["projects"], expected);
        assert_eq!(projects(bridge), expected);
    }
}

#[test]
fn a_created_project_is_returned_and_listed_and_its_name_stays_unique() {
    for remote in [false, true] {
        let (_server, mut bridge) = fixture(remote);
        let created = create_project(&mut bridge, "  Globex  ");
        let project = &created["data"]["project"];
        assert_eq!(project["name"], "Globex", "remote={remote}: {created}");
        assert_eq!(project["archived"], false);
        let listed = projects(&bridge);
        assert_eq!(listed, json!([project]));

        assert_eq!(
            create_project(&mut bridge, "GLOBEX"),
            failure("Another project already has this name", "general"),
            "remote={remote}"
        );
        assert_eq!(
            create_project(&mut bridge, " "),
            failure("project name must not be empty", "general")
        );
        assert_eq!(projects(&bridge), listed);
    }
}

#[test]
fn a_project_rename_applies_only_to_the_reviewed_name() {
    for remote in [false, true] {
        let (server, mut bridge) = fixture(remote);
        let id = new_project(&mut bridge, "Globex");
        let renamed = rename_project(&mut bridge, &id, "Globex", "Globex Inc");
        assert_eq!(
            renamed["data"]["project"],
            json!({ "id": id, "name": "Globex Inc", "archived": false }),
            "remote={remote}: {renamed}"
        );

        let mut writer = open_at(&server.database_path()).unwrap();
        rename_project(&mut writer, &id, "Globex Inc", "Globex Ltd");
        assert_eq!(
            rename_project(&mut bridge, &id, "Globex Inc", "Globex AG"),
            failure("Project changed in the meantime", "conflict"),
            "remote={remote}"
        );
        // The refused rename reloaded the projects.
        assert_eq!(projects(&bridge)[0]["name"], "Globex Ltd");
    }
}

#[test]
fn a_task_is_created_in_a_project_or_in_none() {
    for remote in [false, true] {
        let (_server, mut bridge) = fixture(remote);
        let project = new_project(&mut bridge, "Globex");
        for (name, chosen) in [("Code review", Some(project.as_str())), ("Planning", None)] {
            let created = create_task(&mut bridge, name, chosen);
            let task = &created["data"]["task"];
            assert_eq!(task["name"], name, "remote={remote}: {created}");
            assert_eq!(task["projectId"], json!(chosen));
            let id = task["id"].as_str().unwrap();
            assert_eq!(listed_project(&bridge, id), json!(chosen));
        }
    }
}

#[test]
fn missing_and_archived_projects_refuse_writes_without_changes() {
    for remote in [false, true] {
        let (server, mut bridge) = fixture(remote);
        let archived = store_archived_project(&server);
        let missing = ProjectId::generate().to_string();
        let task = first_task(&bridge);
        let before = test_task_values(&bridge.application);
        for (project, message) in [
            (&missing, "Project not found"),
            (&archived, "Project is archived"),
        ] {
            for refused in [
                create_task(&mut bridge, "Code review", Some(project)),
                move_task(&mut bridge, &task, None, Some(project)),
            ] {
                assert_eq!(refused, failure(message, "general"), "remote={remote}");
            }
        }
        assert_eq!(
            rename_project(&mut bridge, &missing, "Globex", "Globex Inc"),
            failure("Project not found", "general"),
            "remote={remote}"
        );
        assert_eq!(test_task_values(&bridge.application), before);
    }
}

#[test]
fn a_task_moves_only_from_the_reviewed_project() {
    for remote in [false, true] {
        let (server, mut bridge) = fixture(remote);
        let globex = new_project(&mut bridge, "Globex");
        let initech = new_project(&mut bridge, "Initech");
        let task = first_task(&bridge);
        for (expected, chosen) in [(None, Some(globex.as_str())), (Some(globex.as_str()), None)] {
            let moved = move_task(&mut bridge, &task, expected, chosen);
            assert_eq!(
                moved["data"]["task"]["id"], task,
                "remote={remote}: {moved}"
            );
            assert_eq!(moved["data"]["task"]["projectId"], json!(chosen));
            assert_eq!(listed_project(&bridge, &task), json!(chosen));
        }

        let mut writer = open_at(&server.database_path()).unwrap();
        move_task(&mut writer, &task, None, Some(&initech));
        assert_eq!(
            move_task(&mut bridge, &task, None, Some(&globex)),
            failure("Task changed in the meantime", "conflict"),
            "remote={remote}"
        );
        // The refused move reloaded the task.
        assert_eq!(listed_project(&bridge, &task), json!(initech));
    }
}

#[test]
fn an_unreachable_server_leaves_project_writes_certain() {
    let (mut server, mut bridge) = fixture(true);
    let project = new_project(&mut bridge, "Globex");
    let task = first_task(&bridge);
    server.stop();
    for failed in [
        create_project(&mut bridge, "Initech"),
        rename_project(&mut bridge, &project, "Globex", "Globex Inc"),
        create_task(&mut bridge, "Code review", Some(&project)),
        move_task(&mut bridge, &task, None, Some(&project)),
    ] {
        assert_eq!(failed["kind"], "unavailable", "{failed}");
        assert_eq!(failed["uncertain"], false, "{failed}");
    }
}

/// Serves an empty task list until the first project or task write, which gets
/// `status` and a body that isn't a result. Every later read fails.
fn server_failing_after_a_write(status: StatusCode) -> Server {
    let written = Arc::new(AtomicBool::new(false));
    let read_written = written.clone();
    let write = move || {
        written.store(true, Ordering::SeqCst);
        async move { (status, Json(json!({ "invalid": "reply" }))) }
    };
    let read = move || {
        let failed = read_written.load(Ordering::SeqCst);
        async move {
            if failed {
                (StatusCode::SERVICE_UNAVAILABLE, Json(json!({})))
            } else {
                let list = json!({ "tasks": [], "active_worklog": null, "projects": [] });
                (StatusCode::OK, Json(list))
            }
        }
    };
    Server::start(
        healthy_router()
            .route("/v1/tasks", get(read).post(write.clone()))
            .route("/v1/tasks/{id}", patch(write.clone()))
            .route("/v1/projects", post(write.clone()))
            .route("/v1/projects/{id}", patch(write)),
    )
}

#[test]
fn a_refused_stale_write_stays_a_conflict_when_the_reload_fails() {
    let id = ProjectId::generate().to_string();
    let rename: &dyn Fn(&mut Bridge) -> Value =
        &|bridge| rename_project(bridge, &id, "Globex", "Globex Inc");
    let movement: &dyn Fn(&mut Bridge) -> Value = &|bridge| move_task(bridge, &id, None, Some(&id));
    for command in [rename, movement] {
        let server = server_failing_after_a_write(StatusCode::CONFLICT);
        let refused = command(&mut server.client());
        assert_eq!(refused["kind"], "conflict", "{refused}");
        assert_eq!(refused["uncertain"], false, "{refused}");
    }
}

#[test]
fn a_project_write_without_a_valid_reply_is_uncertain() {
    let id = ProjectId::generate().to_string();
    let commands: [&dyn Fn(&mut Bridge) -> Value; 4] = [
        &|bridge| create_project(bridge, "Globex"),
        &|bridge| rename_project(bridge, &id, "Globex", "Globex Inc"),
        &|bridge| create_task(bridge, "Code review", Some(&id)),
        &|bridge| move_task(bridge, &id, None, Some(&id)),
    ];
    for command in commands {
        let server = server_failing_after_a_write(StatusCode::OK);
        let lost = command(&mut server.client());
        assert_eq!(lost["uncertain"], true, "{lost}");
    }
}

#[test]
fn project_commands_reject_invalid_c_inputs_without_writes() {
    let directory = tempfile::tempdir().unwrap();
    let mut bridge = open_fixture(&directory.path().join("inputs.db")).unwrap();
    let project = text(&new_project(&mut bridge, "Globex"));
    let task = text(&first_task(&bridge));
    let (reviewed, name, at) = (text("Globex"), text("Initech"), text(AT));
    let (project, task) = (project.as_ptr(), task.as_ptr());
    let (reviewed, name, at) = (reviewed.as_ptr(), name.as_ptr(), at.as_ptr());
    let (invalid, blank) = (text("invalid"), text(" "));
    let (invalid, blank, null) = (invalid.as_ptr(), blank.as_ptr(), ptr::null());
    let before = cached_task_list(&bridge.application);
    let bridge_pointer: *mut Bridge = &mut bridge;
    // SAFETY: Inputs are null or live C strings, and bridge access is exclusive.
    unsafe {
        let closed = ptr::null_mut();
        for (result, message) in [
            (
                tt_bridge_create_project_at(closed, name, at),
                "Database is not open",
            ),
            (
                tt_bridge_create_project_at(bridge_pointer, null, at),
                "Invalid project name",
            ),
            (
                tt_bridge_create_project_at(bridge_pointer, name, invalid),
                "Invalid creation timestamp",
            ),
            (
                tt_bridge_rename_project_with_expected_name_at(closed, project, reviewed, name, at),
                "Database is not open",
            ),
            (
                tt_bridge_rename_project_with_expected_name_at(
                    bridge_pointer,
                    invalid,
                    reviewed,
                    name,
                    at,
                ),
                "Invalid project ID",
            ),
            (
                tt_bridge_rename_project_with_expected_name_at(
                    bridge_pointer,
                    project,
                    null,
                    name,
                    at,
                ),
                "Invalid reviewed project name",
            ),
            (
                tt_bridge_rename_project_with_expected_name_at(
                    bridge_pointer,
                    project,
                    reviewed,
                    blank,
                    at,
                ),
                "project name must not be empty",
            ),
            (
                tt_bridge_rename_project_with_expected_name_at(
                    bridge_pointer,
                    project,
                    reviewed,
                    name,
                    invalid,
                ),
                "Invalid rename timestamp",
            ),
            (
                tt_bridge_create_task_in_project_at(closed, name, project, at),
                "Database is not open",
            ),
            (
                tt_bridge_create_task_in_project_at(bridge_pointer, blank, project, at),
                "task name must not be empty",
            ),
            (
                tt_bridge_create_task_in_project_at(bridge_pointer, name, invalid, at),
                "Invalid project ID",
            ),
            (
                tt_bridge_create_task_in_project_at(bridge_pointer, name, project, invalid),
                "Invalid creation timestamp",
            ),
            (
                tt_bridge_move_task_to_project_at(closed, task, null, project, at),
                "Database is not open",
            ),
            (
                tt_bridge_move_task_to_project_at(bridge_pointer, invalid, null, project, at),
                "Invalid task ID",
            ),
            (
                tt_bridge_move_task_to_project_at(bridge_pointer, task, invalid, project, at),
                "Invalid reviewed project ID",
            ),
            (
                tt_bridge_move_task_to_project_at(bridge_pointer, task, null, invalid, at),
                "Invalid project ID",
            ),
            (
                tt_bridge_move_task_to_project_at(bridge_pointer, task, null, project, invalid),
                "Invalid move timestamp",
            ),
        ] {
            assert_eq!(response(result), failure(message, "general"));
        }
    }
    assert_eq!(cached_task_list(&bridge.application), before);
}

#[test]
fn a_search_reads_all_tasks_those_of_a_project_or_those_without_one() {
    for remote in [false, true] {
        let (_server, mut bridge) = fixture(remote);
        let globex = new_project(&mut bridge, "Globex");
        let (name, at) = (text("Code review"), text(AT));
        let mut create = |project: Option<&CString>| {
            // SAFETY: All inputs remain live and this test owns exclusive bridge access.
            let created = response(unsafe {
                tt_bridge_create_task_in_project_at(
                    &mut bridge,
                    name.as_ptr(),
                    pointer(project),
                    at.as_ptr(),
                )
            });
            created["data"]["task"]["id"].clone()
        };
        let in_globex = create(Some(&text(&globex)));
        let without = create(None);
        let mut search = |query: &str, project: Option<&str>| {
            let (query, project) = (text(query), project.map(text));
            // SAFETY: All inputs remain live and this test owns exclusive bridge access.
            response(unsafe {
                tt_bridge_search_tasks(&mut bridge, query.as_ptr(), pointer(project.as_ref()))
            })
        };
        assert_eq!(search("code glo", None)["data"], json!([in_globex]));
        assert_eq!(search("code", Some(&globex))["data"], json!([in_globex]));
        assert_eq!(search("code", Some(""))["data"], json!([without]));
        assert_eq!(search("code", Some("p1"))["error"], "Invalid project ID");
    }
}

#[test]
fn only_the_move_candidates_with_projects_are_found_through_their_project() {
    for remote in [false, true] {
        let (_server, mut bridge) = fixture(remote);
        let globex = new_project(&mut bridge, "Globex");
        let mut create = |name: &str| {
            create_task(&mut bridge, name, Some(&globex))["data"]["task"]["id"].clone()
        };
        let source = create("Code review");
        let destination = create("Mail");
        let (source, query) = (text(source.as_str().unwrap()), text("glo"));
        // SAFETY: All inputs remain live and this test owns exclusive bridge access.
        let (by_name, with_projects) = unsafe {
            (
                tt_bridge_move_candidates(&mut bridge, source.as_ptr(), query.as_ptr()),
                tt_bridge_move_candidates_with_projects(
                    &mut bridge,
                    source.as_ptr(),
                    query.as_ptr(),
                ),
            )
        };
        assert_eq!(response(by_name)["data"], json!([]));
        assert_eq!(
            response(with_projects)["data"],
            json!([{ "id": destination, "name": "Mail" }])
        );
    }
}
