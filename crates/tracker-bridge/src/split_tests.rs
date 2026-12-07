use super::*;
use crate::test_support::*;
use tracker_domain::Worklog;

fn split(
    bridge: &mut Bridge,
    reviewed: &Worklog,
    split_at: &str,
    moved_half: Option<&str>,
    destination: Option<TaskId>,
) -> Value {
    let id = CString::new(reviewed.id().to_string()).unwrap();
    let task = CString::new(reviewed.task_id().to_string()).unwrap();
    let start = CString::new(timestamp(reviewed.start())).unwrap();
    let end = reviewed
        .end()
        .map(|value| CString::new(timestamp(value)).unwrap());
    let split_at = CString::new(split_at).unwrap();
    let moved_half = moved_half.map(|half| CString::new(half).unwrap());
    let destination = destination.map(|id| CString::new(id.to_string()).unwrap());
    let occurred_at = CString::new(timestamp(at(1_000))).unwrap();
    let optional =
        |value: &Option<CString>| value.as_ref().map_or(ptr::null(), |text| text.as_ptr());
    // SAFETY: The bridge and all strings remain live, with exclusive bridge access.
    response(unsafe {
        tt_bridge_split_worklog_at(
            bridge,
            id.as_ptr(),
            task.as_ptr(),
            start.as_ptr(),
            optional(&end),
            split_at.as_ptr(),
            optional(&moved_half),
            optional(&destination),
            occurred_at.as_ptr(),
        )
    })
}

fn halves(result: &Value) -> (Value, Value) {
    assert!(result.get("error").is_none(), "{result}");
    (
        result["data"]["earlier"].clone(),
        result["data"]["later"].clone(),
    )
}

#[test]
fn completed_split_returns_both_halves_and_stores_them() {
    let directory = tempfile::tempdir().unwrap();
    let mut bridge = open_fixture(&directory.path().join("split.db")).unwrap();
    let task = bridge.application.tasks(TaskOrdering::default())[0]
        .task
        .id();
    let original = record(&mut bridge, task, 100, Some(200));

    let (earlier, later) = halves(&split(
        &mut bridge,
        &original,
        &timestamp(at(150)),
        None,
        None,
    ));

    assert_eq!(earlier["id"], original.id().to_string());
    assert_eq!(earlier["taskId"], task.to_string());
    assert_eq!(earlier["start"], timestamp(at(100)));
    assert_eq!(earlier["end"], timestamp(at(150)));
    assert_ne!(later["id"], earlier["id"]);
    assert_eq!(later["taskId"], task.to_string());
    assert_eq!(later["start"], timestamp(at(150)));
    assert_eq!(later["end"], timestamp(at(200)));
    let history = bridge.application.worklogs_for_task(task, None).unwrap();
    assert_eq!(history.worklogs.len(), 2);
}

#[test]
fn splitting_the_running_worklog_can_move_tracking_to_another_task() {
    let directory = tempfile::tempdir().unwrap();
    let mut bridge = open_fixture(&directory.path().join("split.db")).unwrap();
    let tasks = bridge.application.tasks(TaskOrdering::default());
    let (source, destination) = (tasks[0].task.id(), tasks[1].task.id());
    let running = record(&mut bridge, source, 100, None);

    let (earlier, later) = halves(&split(
        &mut bridge,
        &running,
        &timestamp(at(150)),
        Some("later"),
        Some(destination),
    ));

    assert_eq!(earlier["taskId"], source.to_string());
    assert_eq!(earlier["end"], timestamp(at(150)));
    assert_eq!(later["taskId"], destination.to_string());
    assert!(later["end"].is_null());
    assert_eq!(test_active_value(&bridge.application), later);
}

#[test]
fn moving_the_earlier_half_keeps_the_running_half_on_its_task() {
    let directory = tempfile::tempdir().unwrap();
    let mut bridge = open_fixture(&directory.path().join("split.db")).unwrap();
    let tasks = bridge.application.tasks(TaskOrdering::default());
    let (source, destination) = (tasks[0].task.id(), tasks[1].task.id());
    let running = record(&mut bridge, source, 100, None);

    let (earlier, later) = halves(&split(
        &mut bridge,
        &running,
        &timestamp(at(150)),
        Some("earlier"),
        Some(destination),
    ));

    assert_eq!(earlier["taskId"], destination.to_string());
    assert_eq!(later["taskId"], source.to_string());
    assert_eq!(test_active_value(&bridge.application), later);
}

#[test]
fn local_split_failures_have_stable_kinds() {
    let directory = tempfile::tempdir().unwrap();
    let mut bridge = open_fixture(&directory.path().join("split.db")).unwrap();
    let tasks = bridge.application.tasks(TaskOrdering::default());
    let (source, destination, archived) =
        (tasks[0].task.id(), tasks[1].task.id(), tasks[2].task.id());
    let original = record(&mut bridge, source, 100, Some(200));
    record(&mut bridge, destination, 160, Some(170));
    archive_cached_task(&mut bridge.application, archived, at(300)).unwrap();
    let stale = Worklog::new(original.id(), source, at(100), Some(at(201))).unwrap();
    let missing = Worklog::new(WorklogId::generate(), source, at(100), Some(at(200))).unwrap();
    let inside = timestamp(at(150));

    for (reviewed, split_at, half, destination, kind) in [
        (&stale, inside.as_str(), None, None, "worklog_changed"),
        (&missing, inside.as_str(), None, None, "worklog_not_found"),
        (
            &original,
            inside.as_str(),
            Some("later"),
            Some(destination),
            "worklog_overlap",
        ),
        (
            &original,
            inside.as_str(),
            Some("later"),
            Some(archived),
            "destination_unavailable",
        ),
        (
            &original,
            inside.as_str(),
            Some("later"),
            Some(TaskId::generate()),
            "destination_unavailable",
        ),
    ] {
        let result = split(&mut bridge, reviewed, split_at, half, destination);
        assert_eq!(result["kind"], kind, "{result}");
        assert_eq!(result["uncertain"], false, "{result}");
    }
    let at_end = timestamp(at(200));
    let result = split(&mut bridge, &original, &at_end, None, None);
    assert_eq!(result["kind"], "general", "{result}");
    assert_eq!(
        result["error"],
        "the split time must be earlier than the worklog end"
    );
    // An invalid split stays general even when its destination is archived.
    let result = split(
        &mut bridge,
        &original,
        &at_end,
        Some("later"),
        Some(archived),
    );
    assert_eq!(result["kind"], "general", "{result}");
    assert_eq!(
        bridge
            .application
            .worklogs_for_task(source, None)
            .unwrap()
            .worklogs,
        vec![original]
    );
}

#[test]
fn split_rejects_invalid_arguments_before_writing() {
    let directory = tempfile::tempdir().unwrap();
    let mut bridge = open_fixture(&directory.path().join("split.db")).unwrap();
    let task = bridge.application.tasks(TaskOrdering::default())[0]
        .task
        .id();
    let original = record(&mut bridge, task, 100, Some(200));
    let inside = timestamp(at(150));

    for (split_at, half, destination, message) in [
        ("not a time", None, None, "Invalid split timestamp"),
        (
            inside.as_str(),
            Some("sideways"),
            None,
            "Invalid split half",
        ),
        (inside.as_str(), Some("Later"), None, "Invalid split half"),
        (
            inside.as_str(),
            Some("\"later\""),
            None,
            "Invalid split half",
        ),
        (inside.as_str(), Some(""), None, "Invalid split half"),
        (
            inside.as_str(),
            Some("later"),
            None,
            "Invalid destination task ID",
        ),
        (
            inside.as_str(),
            None,
            Some(task),
            "A destination task needs a split half",
        ),
    ] {
        let result = split(&mut bridge, &original, split_at, half, destination);
        assert_eq!(result["error"], message, "{result}");
    }
    let id = CString::new(original.id().to_string()).unwrap();
    let task_text = CString::new(task.to_string()).unwrap();
    let start = CString::new(timestamp(at(200))).unwrap();
    let end = CString::new(timestamp(at(100))).unwrap();
    let split_at = CString::new(inside).unwrap();
    // SAFETY: The bridge and all strings remain live, with exclusive bridge access.
    let reversed = response(unsafe {
        tt_bridge_split_worklog_at(
            &mut bridge,
            id.as_ptr(),
            task_text.as_ptr(),
            start.as_ptr(),
            end.as_ptr(),
            split_at.as_ptr(),
            ptr::null(),
            ptr::null(),
            split_at.as_ptr(),
        )
    });
    assert_eq!(reversed["error"], "worklog end must not precede its start");
    let start = CString::new(timestamp(at(100))).unwrap();
    let end = CString::new(timestamp(at(200))).unwrap();
    let not_a_time = CString::new("not a time").unwrap();
    // SAFETY: The bridge and all strings remain live, with exclusive bridge access.
    let bad_now = response(unsafe {
        tt_bridge_split_worklog_at(
            &mut bridge,
            id.as_ptr(),
            task_text.as_ptr(),
            start.as_ptr(),
            end.as_ptr(),
            split_at.as_ptr(),
            ptr::null(),
            ptr::null(),
            not_a_time.as_ptr(),
        )
    });
    assert_eq!(bad_now["error"], "Invalid operation timestamp");
    // SAFETY: A null bridge is rejected before any argument is read.
    let closed = response(unsafe {
        tt_bridge_split_worklog_at(
            ptr::null_mut(),
            ptr::null(),
            ptr::null(),
            ptr::null(),
            ptr::null(),
            ptr::null(),
            ptr::null(),
            ptr::null(),
            ptr::null(),
        )
    });
    assert_eq!(closed["error"], "Database is not open");
    assert_eq!(
        bridge
            .application
            .worklogs_for_task(task, None)
            .unwrap()
            .worklogs,
        vec![original]
    );
}

#[test]
fn remote_split_round_trips_and_classifies_conflicts() {
    let mut server = FixtureServer::start();
    let mut writer = open_at(&server.database_path()).unwrap();
    let tasks = writer.application.tasks(TaskOrdering::default());
    let (source, destination) = (tasks[0].task.id(), tasks[1].task.id());
    let original = record(&mut writer, source, 100, Some(200));
    let mut bridge = server.client();

    let (earlier, later) = halves(&split(
        &mut bridge,
        &original,
        &timestamp(at(150)),
        Some("earlier"),
        Some(destination),
    ));
    assert_eq!(earlier["taskId"], destination.to_string());
    assert_eq!(later["taskId"], source.to_string());

    let mut stale_client = server.client();
    let result = split(
        &mut stale_client,
        &original,
        &timestamp(at(120)),
        None,
        None,
    );
    assert_eq!(result["kind"], "worklog_changed", "{result}");
    assert_eq!(result["uncertain"], false);

    let reviewed = Worklog::new(original.id(), destination, at(100), Some(at(150))).unwrap();
    let result = split(
        &mut server.client(),
        &reviewed,
        &timestamp(at(120)),
        Some("later"),
        Some(destination),
    );
    assert_eq!(result["kind"], "general", "{result}");
    assert_eq!(
        result["error"],
        "a split half must move to a different task"
    );

    server.stop();
    let result = split(&mut bridge, &original, &timestamp(at(130)), None, None);
    assert_eq!(result["kind"], "unavailable", "{result}");
}

#[test]
fn a_server_without_the_split_route_asks_for_an_update() {
    let directory = tempfile::tempdir().unwrap();
    let mut writer = open_fixture(&directory.path().join("old.db")).unwrap();
    let tasks = writer.application.tasks(TaskOrdering::default());
    let original = record(&mut writer, tasks[0].task.id(), 100, Some(200));
    let resources = resource_dtos(tasks, None);
    let server = Server::start(healthy_router().merge(resource_router(resources)));
    let mut bridge = server.client();

    let result = split(&mut bridge, &original, &timestamp(at(150)), None, None);

    assert_eq!(
        result["error"],
        "The tracker server doesn't support this command. Update the server."
    );
}
