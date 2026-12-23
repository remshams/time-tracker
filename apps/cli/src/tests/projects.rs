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
