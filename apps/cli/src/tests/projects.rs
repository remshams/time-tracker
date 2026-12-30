use std::slice;

use serde_json::{Value, json};

use super::remote::Server;
use super::{T0, T1, T2, T3, command};
use crate::CliError;

const UNKNOWN: &str = "00000000-0000-7000-8000-000000000001";

type Run<'a> = &'a dyn Fn(&str, &[&str]) -> Result<Value, CliError>;

/// Runs a scenario against a new local database and against a new server.
fn on_both_backends(scenario: impl Fn(Run)) {
    let temp = tempfile::tempdir().unwrap();
    let path = temp.path().join("tt.db");
    scenario(&|at, arguments| command(&path, at, arguments));
    let server = Server::start();
    scenario(&|at, arguments| server.command(at, arguments));
}

fn id(value: &Value) -> &str {
    value["id"].as_str().unwrap()
}

fn assert_refused(result: Result<Value, CliError>, message: &str) {
    let error = result.unwrap_err();
    assert_eq!(
        (error.code, error.exit_code, error.message.as_str()),
        ("operation_failed", 3, message)
    );
}

#[test]
fn projects_are_created_renamed_and_listed() {
    on_both_backends(|run| {
        assert_eq!(
            run(T0, &["projects", "list"]).unwrap(),
            json!({"projects": []})
        );
        let globex = run(T1, &["projects", "create", "  Globex  "]).unwrap();
        assert_eq!(
            globex,
            json!({
                "id": id(&globex),
                "name": "Globex",
                "archived": false,
                "created_at": T1,
                "updated_at": T1,
            })
        );
        let initech = run(T1, &["projects", "create", "Initech"]).unwrap();
        let renamed = run(T2, &["projects", "rename", id(&globex), "Globex Inc"]).unwrap();
        assert_eq!(
            renamed,
            json!({
                "id": id(&globex),
                "name": "Globex Inc",
                "archived": false,
                "created_at": T1,
                "updated_at": T2,
            })
        );
        let listed = run(T3, &["projects", "list"]).unwrap();
        let listed = listed["projects"].as_array().unwrap();
        let mut expected = [renamed, initech];
        expected.sort_by(|one, other| id(one).cmp(id(other)));
        assert_eq!(listed, &expected);
    });
}

#[test]
fn a_taken_name_and_an_unknown_project_change_nothing() {
    on_both_backends(|run| {
        let globex = run(T0, &["projects", "create", "Globex"]).unwrap();
        let initech = run(T0, &["projects", "create", "Initech"]).unwrap();
        let before = run(T0, &["projects", "list"]).unwrap();
        let taken = "Another project already has this name";
        assert_refused(run(T1, &["projects", "create", "GLOBEX"]), taken);
        assert_refused(
            run(T1, &["projects", "rename", id(&initech), "globex"]),
            taken,
        );
        assert_refused(
            run(T1, &["projects", "rename", UNKNOWN, "Hooli"]),
            "Project not found",
        );
        assert_eq!(run(T1, &["projects", "list"]).unwrap(), before);

        let task = run(T1, &["tasks", "create", "Review", "--project", id(&globex)]).unwrap();
        assert_refused(
            run(T2, &["tasks", "create", "Lost", "--project", UNKNOWN]),
            "Project not found",
        );
        assert_refused(
            run(T2, &["tasks", "set-project", id(&task), UNKNOWN]),
            "Project not found",
        );
        assert_refused(
            run(T2, &["tasks", "set-project", UNKNOWN, id(&globex)]),
            "Task not found",
        );
        let tasks = run(T2, &["tasks", "list"]).unwrap();
        assert_eq!(tasks["tasks"].as_array().unwrap().len(), 1);
        assert_eq!(tasks["tasks"][0]["task"], task);
    });
}

#[test]
fn tasks_are_created_in_a_project_and_moved_between_projects_and_none() {
    on_both_backends(|run| {
        let globex = run(T0, &["projects", "create", "Globex"]).unwrap();
        let initech = run(T0, &["projects", "create", "Initech"]).unwrap();
        let task = run(T1, &["tasks", "create", "Review", "--project", id(&globex)]).unwrap();
        assert_eq!(task["project_id"], globex["id"]);

        for (arguments, project) in [
            (vec![id(&initech)], &initech["id"]),
            (vec!["--none"], &Value::Null),
            (vec![id(&globex)], &globex["id"]),
        ] {
            let mut set = vec!["tasks", "set-project", id(&task)];
            set.extend(arguments);
            let moved = run(T2, &set).unwrap();
            assert_eq!(&moved["project_id"], project);
            assert_eq!(run(T3, &["tasks", "get", id(&task)]).unwrap(), moved);
        }
    });
}

const HOUR_US: i64 = 3_600_000_000;

/// Creates one hour each for two tasks in Globex, one of them archived, for a
/// task without a project and, still running at 04:00, for a task in Initech.
/// Returns the projects and the tasks in the order of their work.
fn track_projects(run: Run) -> ([Value; 2], [Value; 4]) {
    let globex = run(T0, &["projects", "create", "Globex"]).unwrap();
    let initech = run(T0, &["projects", "create", "Initech"]).unwrap();
    let create = |name: &str, project: Option<&Value>| {
        let mut arguments = vec!["tasks", "create", name];
        if let Some(project) = project {
            arguments.extend(["--project", id(project)]);
        }
        run(T0, &arguments).unwrap()
    };
    let review = create("Review", Some(&globex));
    let retired = create("Retired", Some(&globex));
    let admin = create("Admin", None);
    let build = create("Build", Some(&initech));
    for (at, task) in [(T0, &review), (T1, &retired), (T2, &admin), (T3, &build)] {
        run(at, &["tracking", "start", id(task)]).unwrap();
    }
    let retired = run(T3, &["tasks", "archive", id(&retired)]).unwrap();
    ([globex, initech], [review, retired, admin, build])
}

#[test]
fn reports_name_projects_and_add_up_their_time() {
    on_both_backends(|run| {
        let ([globex, initech], tasks) = track_projects(run);
        let now = "2026-01-01T04:00:00Z";
        let end = "2026-01-02T00:00:00Z";
        let arguments = ["reports", "--start", T0, "--end", end, "--timezone", "UTC"];
        let report = run(now, &arguments).unwrap();

        // Rows of equal length come in the order of their task IDs.
        let mut rows: Vec<_> = tasks
            .iter()
            .zip([json!("Globex"), json!("Globex"), Value::Null, json!("Initech")])
            .map(|(task, project)| {
                json!({"task": task, "duration_us": HOUR_US, "project_name": project})
            })
            .collect();
        rows.sort_by(|one, other| id(&one["task"]).cmp(id(&other["task"])));
        assert_eq!(
            report,
            json!({
                "start": T0, "end": end, "timezone": "UTC", "as_of": now,
                "rows": rows,
                "total_us": 4 * HOUR_US,
                "project_totals": [
                    {"project_id": globex["id"], "project_name": "Globex", "duration_us": 2 * HOUR_US},
                    {"project_id": initech["id"], "project_name": "Initech", "duration_us": HOUR_US},
                    {"project_id": null, "project_name": null, "duration_us": HOUR_US},
                ],
            })
        );
    });
}

#[test]
fn task_lists_name_projects_and_can_be_limited_to_one() {
    on_both_backends(|run| {
        let ([globex, _], _) = track_projects(run);
        let list = |options: &[&str]| -> Vec<(String, Value)> {
            let mut arguments = vec!["tasks", "list", "--sort", "created"];
            arguments.extend(options);
            let mut tasks: Vec<_> = run(T3, &arguments).unwrap()["tasks"]
                .as_array()
                .unwrap()
                .iter()
                .map(|item| {
                    let name = item["task"]["name"].as_str().unwrap().to_owned();
                    (name, item["project_name"].clone())
                })
                .collect();
            tasks.sort_by(|one, other| one.0.cmp(&other.0));
            tasks
        };
        let named = |name: &str, project: Value| (name.to_owned(), project);
        let review = named("Review", json!("Globex"));
        let retired = named("Retired", json!("Globex"));
        assert_eq!(
            list(&[]),
            [
                named("Admin", Value::Null),
                named("Build", json!("Initech")),
                review.clone(),
            ]
        );
        let globex = id(&globex);
        assert_eq!(list(&["--project", globex]), slice::from_ref(&review));
        assert_eq!(
            list(&["--project", globex, "--state", "all"]),
            [retired.clone(), review]
        );
        assert_eq!(
            list(&["--project", globex, "--state", "all", "--search", "tired"]),
            [retired]
        );
        assert_eq!(list(&["--project", globex, "--search", "Build"]), []);
        assert_refused(
            run(T3, &["tasks", "list", "--project", UNKNOWN]),
            "Project not found",
        );
    });
}

#[test]
fn invalid_project_names_fail_before_a_database_is_created() {
    let temp = tempfile::tempdir().unwrap();
    let path = temp.path().join("tt.db");
    for arguments in [
        ["projects", "create", " "].as_slice(),
        &["projects", "rename", UNKNOWN, " "],
    ] {
        let error = command(&path, T0, arguments).unwrap_err();
        assert_eq!((error.code, error.exit_code), ("invalid_input", 2));
    }
    assert!(!path.exists());
}
