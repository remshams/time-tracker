use std::{sync::mpsc, thread};

use jiff::tz::TimeZone;
use jiff::{SignedDuration, Timestamp};
use tempfile::TempDir;
use tokio::sync::oneshot;
use tracker_application::worklog_days::LocalDateOutOfRange;
use tracker_application::{
    ApplicationError, ClearActiveTaskOutcome, SetActiveTaskOutcome, TaskOrdering,
    TrackerApplication,
};
use tracker_client::TrackerBackend;
use tracker_domain::{
    DailyNote, DailyNoteText, InactivityPeriod, ProjectName, TaskName, WorklogTimes,
};
use tracker_storage::SqliteRepository;

struct Server {
    _directory: TempDir,
    endpoint: String,
    shutdown: Option<oneshot::Sender<()>>,
    thread: Option<thread::JoinHandle<()>>,
}

impl Server {
    fn start() -> Self {
        let directory = TempDir::new().unwrap();
        let database = directory.path().join("tracker.sqlite3");
        let router = tracker_server::router_for_database(&database).unwrap();
        Self::with_router(directory, router)
    }

    fn with_router(directory: TempDir, router: axum::Router) -> Self {
        let (address_tx, address_rx) = mpsc::channel();
        let (shutdown, stopped) = oneshot::channel();
        let thread = thread::spawn(move || {
            tokio::runtime::Builder::new_current_thread()
                .enable_all()
                .build()
                .unwrap()
                .block_on(async {
                    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
                    address_tx.send(listener.local_addr().unwrap()).unwrap();
                    axum::serve(listener, router)
                        .with_graceful_shutdown(async {
                            let _ = stopped.await;
                        })
                        .await
                        .unwrap();
                });
        });
        Self {
            _directory: directory,
            endpoint: format!("http://{}/", address_rx.recv().unwrap()),
            shutdown: Some(shutdown),
            thread: Some(thread),
        }
    }

    fn stop(&mut self) {
        if let Some(shutdown) = self.shutdown.take() {
            let _ = shutdown.send(());
        }
        if let Some(thread) = self.thread.take() {
            thread.join().unwrap();
        }
    }
}

impl Drop for Server {
    fn drop(&mut self) {
        self.stop();
    }
}

fn local() -> TrackerBackend {
    TrackerBackend::Local(
        TrackerApplication::load(SqliteRepository::open_in_memory().unwrap()).unwrap(),
    )
}

fn at(seconds: i64) -> Timestamp {
    Timestamp::new(1_800_000_000 + seconds, 0).unwrap()
}
fn name(value: &str) -> TaskName {
    TaskName::new(value).unwrap()
}

#[tokio::test]
async fn selected_backends_preserve_task_tracking_history_and_report_workflows() {
    let server = Server::start();
    for mut backend in [local(), TrackerBackend::remote(&server.endpoint).unwrap()] {
        let remote = backend.is_remote();
        assert_eq!(backend.remote_application().is_some(), remote);
        backend.check_connection().await.unwrap();
        backend.refresh_task_list().await.unwrap();
        let first = backend
            .create_task(name("First project"), at(0))
            .await
            .unwrap();
        let second = backend
            .create_task(name("Second project"), at(1))
            .await
            .unwrap();
        let renamed = backend
            .rename_task(first.id(), name("Renamed project"), at(2))
            .await
            .unwrap();
        assert_eq!(renamed.name(), &name("Renamed project"));
        let renamed = backend
            .rename_task_with_expected_name(
                first.id(),
                renamed.name(),
                name("Reviewed project"),
                at(3),
            )
            .await
            .unwrap();
        assert_eq!(renamed.name(), &name("Reviewed project"));
        assert_eq!(backend.read_task(first.id()).await.unwrap().task, renamed);
        assert_eq!(
            backend.move_candidates(first.id(), "Second")[0].id,
            second.id()
        );
        assert!(
            backend
                .search_active_tasks("Second", tracker_application::SearchedProject::Any)
                .contains(&second.id())
        );

        let SetActiveTaskOutcome::Started { worklog: started } = backend
            .start_tracking_if_idle(first.id(), at(10))
            .await
            .unwrap()
        else {
            panic!("tracking should start");
        };
        assert_eq!(
            match backend.current_tracking() {
                tracker_domain::TrackingState::Running { worklog } => worklog.id(),
                _ => panic!("tracking must be running"),
            },
            started.id()
        );
        assert!(matches!(
            backend.set_active_task(first.id(), at(11)).await.unwrap(),
            SetActiveTaskOutcome::AlreadyActive { .. }
        ));
        let SetActiveTaskOutcome::Switched {
            started: second_active,
            stopped,
        } = backend
            .set_active_task_with_expected_active(second.id(), Some(started.id()), at(20))
            .await
            .unwrap()
        else {
            panic!("tracking should switch");
        };
        assert_eq!(stopped.id(), started.id());
        assert_eq!(stopped.end(), Some(at(20)));
        let ClearActiveTaskOutcome::Stopped { worklog: completed } = backend
            .clear_active_task(second_active.id(), at(30))
            .await
            .unwrap()
        else {
            panic!("tracking should stop");
        };
        assert_eq!(completed.end(), Some(at(30)));

        let page = backend.worklogs_for_task(first.id(), None).await.unwrap();
        assert_eq!(page.worklogs, vec![stopped.clone()]);
        assert_eq!(backend.all_worklogs(None).await.unwrap().worklogs.len(), 2);
        let corrected = backend
            .correct_worklog(
                stopped.id(),
                stopped.times(),
                WorklogTimes::new(at(12), Some(at(18))),
                at(31),
            )
            .await
            .unwrap();
        assert_eq!(corrected.times(), WorklogTimes::new(at(12), Some(at(18))));
        let moved = backend
            .move_worklog(corrected.id(), first.id(), corrected.times(), second.id())
            .await
            .unwrap();
        assert_eq!(moved.task_id(), second.id());
        assert!(
            backend
                .worklogs_for_task(first.id(), None)
                .await
                .unwrap()
                .worklogs
                .is_empty()
        );
        let report = backend.report(at(0), at(40), at(35)).await.unwrap();
        assert_eq!(report.total, SignedDuration::from_secs(16));
        assert_eq!(report.now, at(35));
        assert_eq!(report.rows.len(), 1);
        assert_eq!(report.rows[0].task_id, second.id());
        assert_eq!(report.rows[0].duration, SignedDuration::from_secs(16));
        let totals = backend.report_totals(at(0), at(40), at(35)).await.unwrap();
        assert_eq!(totals.rows[0].task.id(), second.id());
        assert_eq!(totals.rows[0].duration, report.rows[0].duration);
        assert_eq!(totals.total, report.total);
        assert_eq!(
            backend
                .refresh_task_list_with_totals(at(0), at(40), at(35))
                .await
                .unwrap()
                .total,
            report.total
        );
        backend
            .delete_completed_worklog(moved.id(), second.id(), moved.times())
            .await
            .unwrap();
        assert_eq!(
            backend.all_worklogs(None).await.unwrap().worklogs,
            vec![completed]
        );

        let archived = backend.archive_task(first.id(), at(41)).await.unwrap();
        assert!(archived.is_archived());
        assert!(
            !backend
                .unarchive_task(first.id(), at(42))
                .await
                .unwrap()
                .is_archived()
        );
        assert!(
            backend
                .archive_task_with_expected_name(first.id(), &name("Reviewed project"), at(43))
                .await
                .unwrap()
                .is_archived()
        );
        backend.refresh_task_list().await.unwrap();
        assert_eq!(backend.tasks(TaskOrdering::RecentlyCreated).len(), 2);
        assert_eq!(backend.task_observation().unwrap().len(), 2);
        assert!(matches!(
            backend.tracking_observation().unwrap(),
            tracker_domain::TrackingState::Idle
        ));
    }
}

#[tokio::test]
async fn selected_backends_create_and_rename_projects_and_move_tasks_between_them() {
    let server = Server::start();
    let project_name = |value| ProjectName::new(value).unwrap();
    for mut backend in [local(), TrackerBackend::remote(&server.endpoint).unwrap()] {
        backend.refresh_task_list().await.unwrap();
        assert!(backend.projects().is_empty());
        let created = backend
            .create_project(project_name("Globex"), at(0))
            .await
            .unwrap();
        assert_eq!(backend.projects(), std::slice::from_ref(&created));
        let renamed = backend
            .rename_project(created.id(), created.name(), project_name("Initech"), at(1))
            .await
            .unwrap();
        assert_eq!(
            (renamed.id(), renamed.name()),
            (created.id(), &project_name("Initech"))
        );
        assert_eq!(backend.projects(), std::slice::from_ref(&renamed));
        backend
            .rename_project(
                created.id(),
                created.name(),
                project_name("Umbrella"),
                at(2),
            )
            .await
            .unwrap_err();
        assert_eq!(backend.projects(), std::slice::from_ref(&renamed));

        let task = backend
            .create_task_in_project(name("Planning"), Some(created.id()), at(3))
            .await
            .unwrap();
        assert_eq!(task.project_id(), Some(created.id()));
        let moved = backend
            .move_task_to_project(task.id(), Some(created.id()), None, at(4))
            .await
            .unwrap();
        assert_eq!((moved.id(), moved.project_id()), (task.id(), None));
        assert_eq!(backend.task_observation().unwrap()[0].task, moved);
        backend
            .move_task_to_project(task.id(), Some(created.id()), None, at(5))
            .await
            .unwrap_err();
    }
}

#[tokio::test]
async fn inactivity_confirmation_keeps_the_reviewed_period_and_candidates() {
    let server = Server::start();
    let now = Timestamp::new(Timestamp::now().as_second(), 0).unwrap();
    for mut backend in [local(), TrackerBackend::remote(&server.endpoint).unwrap()] {
        backend.refresh_task_list().await.unwrap();
        let old = backend
            .create_task(
                name("Old project"),
                now - SignedDuration::from_hours(24 * 20),
            )
            .await
            .unwrap();
        let recent = backend
            .create_task(name("Recent project"), now - SignedDuration::from_hours(24))
            .await
            .unwrap();
        let period = InactivityPeriod::new(7).unwrap();
        let preview = backend.preview_inactive_tasks(now, period).await.unwrap();
        assert_eq!(preview.as_of(), now);
        assert_eq!(preview.days(), 7);
        assert_eq!(preview.tasks(), std::slice::from_ref(&old));
        assert_eq!(backend.archive_inactive_tasks(preview).await.unwrap(), 1);
        assert!(backend.task(old.id()).unwrap().is_archived());
        assert!(!backend.task(recent.id()).unwrap().is_archived());
    }
}

#[tokio::test]
async fn incompatible_server_protocol_is_reported_without_adopting_state() {
    let router = axum::Router::new().route(
        "/v1/health",
        axum::routing::get(|| async {
            axum::Json(tracker_protocol::HealthDto {
                status: "ok".to_owned(),
                protocol_version: tracker_protocol::VERSION + 1,
            })
        }),
    );
    let server = Server::with_router(TempDir::new().unwrap(), router);
    let mut backend = TrackerBackend::remote(&server.endpoint).unwrap();
    let error = backend
        .refresh_task_list()
        .await
        .unwrap_err()
        .into_application_error();
    assert_eq!(
        error.failure().message(),
        format!(
            "Server uses protocol {}, this app uses {}",
            tracker_protocol::VERSION + 1,
            tracker_protocol::VERSION
        )
    );
    assert!(backend.is_remote());
    assert!(backend.task_observation().is_none());
    assert!(backend.tracking_observation().is_none());
    assert!(backend.tasks(TaskOrdering::default()).is_empty());
}

#[tokio::test]
async fn selected_backends_save_and_read_daily_notes() {
    let server = Server::start();
    for mut backend in [local(), TrackerBackend::remote(&server.endpoint).unwrap()] {
        let task = backend.create_task(name("Project"), at(0)).await.unwrap();
        let date = "2026-12-02".parse().unwrap();
        let text = DailyNoteText::new("Planned").unwrap();
        let note = DailyNote::new(task.id(), date, text.clone());

        let saved = backend
            .save_daily_note(task.id(), date, None, Some(&text), at(1))
            .await
            .unwrap();

        assert_eq!(saved, Some(note.clone()));
        assert_eq!(backend.daily_notes(date).await.unwrap(), vec![note]);
    }
}

#[tokio::test]
async fn remote_disconnect_keeps_the_selected_backend_and_last_confirmed_state() {
    let mut server = Server::start();
    let mut backend = TrackerBackend::remote(&server.endpoint).unwrap();
    assert!(backend.task_observation().is_none());
    assert!(backend.tracking_observation().is_none());
    backend.refresh_task_list().await.unwrap();
    let task = backend
        .create_task(name("Server project"), at(0))
        .await
        .unwrap();
    let confirmed = backend.task_observation().unwrap();
    server.stop();
    assert!(
        backend
            .check_connection()
            .await
            .unwrap_err()
            .is_unavailable()
    );
    let error = backend
        .refresh_task_list()
        .await
        .unwrap_err()
        .into_application_error();
    assert!(matches!(
        error,
        tracker_application::ApplicationError::RemoteUnavailable(_)
    ));
    assert!(backend.is_remote());
    assert_eq!(backend.task_observation().unwrap(), confirmed);
    assert!(
        backend
            .create_task(name("Offline project"), at(1))
            .await
            .is_err()
    );
    assert_eq!(backend.task(task.id()).unwrap(), &task);
    assert_eq!(backend.tasks(TaskOrdering::default()).len(), 1);
}

#[tokio::test]
async fn local_guarded_task_commands_preserve_names_changed_by_another_writer() {
    let directory = TempDir::new().unwrap();
    let path = directory.path().join("tracker.sqlite3");
    let mut backend = TrackerBackend::Local(
        TrackerApplication::load(SqliteRepository::open(&path).unwrap()).unwrap(),
    );
    let reviewed = backend
        .create_task(name("Reviewed name"), at(0))
        .await
        .unwrap();
    let writer = SqliteRepository::open(&path).unwrap();
    let changed = writer
        .rename_task(reviewed.id(), name("Updated name"), at(1))
        .unwrap();
    backend.refresh_task_list().await.unwrap();
    for result in [
        backend
            .rename_task_with_expected_name(
                reviewed.id(),
                reviewed.name(),
                name("Draft name"),
                at(2),
            )
            .await,
        backend
            .archive_task_with_expected_name(reviewed.id(), reviewed.name(), at(2))
            .await,
    ] {
        assert!(
            matches!(result, Err(tracker_application::ApplicationError::Repository(
            tracker_application::RepositoryError::TaskChanged { id }
        )) if id == reviewed.id())
        );
        assert_eq!(
            writer.find_task(reviewed.id()).unwrap(),
            Some(changed.clone())
        );
        assert_eq!(backend.task(reviewed.id()), Some(&changed));
    }
}

#[tokio::test]
async fn local_guarded_tracking_preserves_a_timer_replaced_by_another_writer() {
    let directory = TempDir::new().unwrap();
    let path = directory.path().join("tracker.sqlite3");
    let mut backend = TrackerBackend::Local(
        TrackerApplication::load(SqliteRepository::open(&path).unwrap()).unwrap(),
    );
    let first = backend.create_task(name("Planning"), at(0)).await.unwrap();
    let second = backend
        .create_task(name("Implementation"), at(1))
        .await
        .unwrap();
    let SetActiveTaskOutcome::Started { worklog } =
        backend.set_active_task(first.id(), at(2)).await.unwrap()
    else {
        panic!("tracking must start");
    };
    let mut writer = TrackerApplication::load(SqliteRepository::open(&path).unwrap()).unwrap();
    writer.clear_active_task(worklog.id(), at(3)).unwrap();
    writer.set_active_task(first.id(), at(4)).unwrap();
    let replacement = writer.current_tracking().clone();
    backend.refresh_task_list().await.unwrap();
    for expected in [None, Some(worklog.id())] {
        assert!(matches!(
            backend
                .set_active_task_with_expected_active(second.id(), expected, at(5))
                .await,
            Err(tracker_application::ApplicationError::TrackingStateChanged)
        ));
        assert_eq!(backend.current_tracking(), &replacement);
        writer.refresh_tracking_resource().unwrap();
        assert_eq!(writer.current_tracking(), &replacement);
    }
}

#[tokio::test]
async fn local_report_results_echo_the_canonical_cutoff() {
    let mut backend = local();
    let now = at(1) + SignedDuration::from_nanos(987);
    let expected = at(1);
    assert_eq!(
        backend.report(at(0), at(2), now).await.unwrap().now,
        expected
    );
    assert_eq!(
        backend
            .refresh_task_list_with_totals(at(0), at(2), now)
            .await
            .unwrap()
            .now,
        expected
    );
}

/// Seconds from `at(0)`, 08:00 UTC on 15 January 2027, to the next midnight.
const MIDNIGHT: i64 = 16 * 3600;

#[tokio::test]
async fn the_day_overview_reads_seven_days_and_keeps_each_whole_worklog() {
    let server = Server::start();
    for mut backend in [local(), TrackerBackend::remote(&server.endpoint).unwrap()] {
        backend.refresh_task_list().await.unwrap();
        let task = backend
            .create_task(name("Night shift"), at(0))
            .await
            .unwrap();
        let SetActiveTaskOutcome::Started { worklog: late } = backend
            .set_active_task(task.id(), at(MIDNIGHT - 1800))
            .await
            .unwrap()
        else {
            panic!("tracking should start");
        };
        backend
            .clear_active_task(late.id(), at(MIDNIGHT + 1800))
            .await
            .unwrap();
        backend
            .set_active_task(task.id(), at(MIDNIGHT + 3600))
            .await
            .unwrap();

        let days = backend
            .day_overview(&TimeZone::UTC, at(MIDNIGHT + 7200))
            .await
            .unwrap();

        let dates: Vec<String> = days.iter().map(|day| day.date.to_string()).collect();
        assert_eq!(
            dates,
            [
                "2027-01-10",
                "2027-01-11",
                "2027-01-12",
                "2027-01-13",
                "2027-01-14",
                "2027-01-15",
                "2027-01-16",
            ]
        );
        assert!(days[..5].iter().all(|day| day.segments.is_empty()));
        assert_eq!(days[5].total_seconds, 1800);
        assert_eq!(days[6].total_seconds, 1800 + 3600);
        let whole_late = WorklogTimes::new(at(MIDNIGHT - 1800), Some(at(MIDNIGHT + 1800)));
        assert_eq!(days[5].segments[0].worklog_times, whole_late);
        assert_eq!(days[6].segments[0].worklog_times, whole_late);
        assert_eq!(
            days[6].segments[1].worklog_times,
            WorklogTimes::new(at(MIDNIGHT + 3600), None)
        );
        assert_eq!(days[6].segments[1].task.id(), task.id());
    }
}

#[tokio::test]
async fn a_day_overview_past_the_supported_dates_is_an_application_error() {
    let mut server = Server::start();
    let endpoint = server.endpoint.clone();
    // The remote backend shows that the range check runs before the read: a
    // read from the stopped server would fail as unavailable instead.
    server.stop();
    let beyond = Timestamp::MAX;
    for mut backend in [local(), TrackerBackend::remote(&endpoint).unwrap()] {
        assert_eq!(
            backend
                .day_overview(&TimeZone::get("Asia/Tokyo").unwrap(), beyond)
                .await,
            Err(ApplicationError::LocalDateOutOfRange(LocalDateOutOfRange))
        );
    }
}

#[tokio::test]
async fn a_chosen_minute_meets_only_the_other_worklogs_of_its_task() {
    let server = Server::start();
    for mut backend in [local(), TrackerBackend::remote(&server.endpoint).unwrap()] {
        backend.refresh_task_list().await.unwrap();
        let mut tasks = Vec::new();
        for name in ["Edited", "Other"] {
            tasks.push(
                backend
                    .create_task(TaskName::new(name).unwrap(), at(0))
                    .await
                    .unwrap()
                    .id(),
            );
        }
        // Edited: 60 to 645 and 900 to 1830, then 3050 on. Other: 645 to 650 and 1840 to 1850.
        let mut worklogs = Vec::new();
        for (task, start, end) in [
            (tasks[0], 60, Some(645)),
            (tasks[1], 645, Some(650)),
            (tasks[0], 900, Some(1830)),
            (tasks[1], 1840, Some(1850)),
            (tasks[0], 3050, None),
        ] {
            let outcome = backend.set_active_task(task, at(start)).await.unwrap();
            let SetActiveTaskOutcome::Started { worklog } = outcome else {
                panic!("tracking should start");
            };
            worklogs.push(worklog.id());
            if let Some(end) = end {
                backend
                    .clear_active_task(worklog.id(), at(end))
                    .await
                    .unwrap();
            }
        }
        let edited = worklogs[2];
        for (start, end, closed) in [
            (Some(600), None, (Some(645), None)),
            (None, Some(3000), (None, Some(3050))),
            (Some(600), Some(3000), (Some(645), Some(3050))),
            // Its own times and another task's don't count.
            (Some(1800), Some(1800), (Some(1800), Some(1800))),
            (None, None, (None, None)),
        ] {
            assert_eq!(
                backend
                    .close_worklog_gaps(edited, tasks[0], start.map(at), end.map(at))
                    .await
                    .unwrap(),
                (closed.0.map(at), closed.1.map(at)),
                "{start:?} to {end:?}"
            );
        }
    }
}
