use jiff::SignedDuration;
use jiff::tz::TimeZone;
use proptest::prelude::*;
use tracker_domain::{ProjectId, TaskId, TaskName, Worklog};

use super::*;

fn at(text: &str) -> Timestamp {
    text.parse().unwrap()
}

fn berlin() -> TimeZone {
    TimeZone::get("Europe/Berlin").unwrap()
}

fn date(text: &str) -> Date {
    text.parse().unwrap()
}

fn task(tag: u128, name: &str) -> Task {
    task_in(tag, name, None)
}

fn project(tag: u128) -> ProjectId {
    ProjectId::from_uuid(uuid::Uuid::from_u128(tag))
}

fn task_in(tag: u128, name: &str, project: Option<ProjectId>) -> Task {
    Task::create_in_project(
        TaskId::from_uuid(uuid::Uuid::from_u128(tag)),
        TaskName::new(name).unwrap(),
        project,
        at("2026-01-01T00:00:00Z"),
    )
}

fn archived(tag: u128, name: &str) -> Task {
    let mut task = task(tag, name);
    assert!(task.archive(at("2026-01-02T00:00:00Z")));
    task
}

fn id(tag: u128) -> WorklogId {
    WorklogId::from_uuid(uuid::Uuid::from_u128(tag))
}

fn row(tag: u128, task: &Task, start: &str, end: Option<&str>) -> TaskWorklog {
    TaskWorklog {
        task: task.clone(),
        worklog: Worklog::new(id(tag), task.id(), at(start), end.map(at)).unwrap(),
    }
}

/// The overview in UTC with the clock at noon on Wednesday 18 November 2026.
fn overview(worklogs: &[TaskWorklog]) -> Vec<OverviewDay> {
    day_overview(worklogs, &TimeZone::UTC, at("2026-11-18T12:00:00Z")).unwrap()
}

fn today(worklogs: &[TaskWorklog]) -> OverviewDay {
    overview(worklogs).pop().unwrap()
}

fn segment_ids(day: &OverviewDay) -> Vec<WorklogId> {
    day.segments
        .iter()
        .map(|part| part.segment.worklog_id)
        .collect()
}

fn axis(day: &OverviewDay) -> (u32, u32) {
    (day.axis.start_hour, day.axis.end_hour)
}

fn gap_bounds(day: &OverviewDay) -> Vec<(Timestamp, Timestamp, i64)> {
    day.gaps
        .iter()
        .map(|gap| (gap.start, gap.end, gap.seconds))
        .collect()
}

fn totals(day: &OverviewDay) -> Vec<(&str, i64)> {
    day.task_totals
        .iter()
        .map(|total| (total.task.name().as_str(), total.seconds))
        .collect()
}

#[test]
fn the_range_reads_from_the_oldest_midnight_to_the_next_midnight() {
    // 23:30 UTC on 17 November is already the 18th in &berlin().
    let range = day_overview_range(&berlin(), at("2026-11-17T23:30:00Z")).unwrap();
    assert_eq!(
        range,
        (at("2026-11-11T23:00:00Z"), at("2026-11-18T23:00:00Z"))
    );
}

#[test]
fn the_range_follows_daylight_saving_at_both_ends() {
    // &berlin() moved its clocks back on 25 October 2026, so the oldest day
    // starts an hour later in UTC than the newest.
    let range = day_overview_range(&berlin(), at("2026-10-28T12:00:00Z")).unwrap();
    assert_eq!(
        range,
        (at("2026-10-21T22:00:00Z"), at("2026-10-28T23:00:00Z"))
    );
}

#[test]
fn the_range_starts_after_a_date_the_time_zone_skipped() {
    // Samoa skipped 30 December 2011, the oldest date of this overview.
    let range = day_overview_range(
        &TimeZone::get("Pacific/Apia").unwrap(),
        at("2012-01-04T12:00:00Z"),
    )
    .unwrap();
    assert_eq!(range.0, at("2011-12-30T10:00:00Z"));
}

#[test]
fn a_range_or_overview_past_the_supported_dates_is_an_error() {
    // The day after the last supported date doesn't exist.
    let last = Timestamp::MAX;
    let tokyo = TimeZone::get("Asia/Tokyo").unwrap();
    assert_eq!(day_overview_range(&tokyo, last), Err(LocalDateOutOfRange));
    // The last date exists, but the next midnight is past the last instant.
    assert_eq!(
        day_overview_range(&TimeZone::UTC, last),
        Err(LocalDateOutOfRange)
    );
    assert_eq!(
        day_overview(&[], &tokyo, last).map(|days| days.len()),
        Ok(7)
    );
    let first = Timestamp::MIN;
    assert_eq!(
        day_overview_range(&TimeZone::UTC, first),
        Err(LocalDateOutOfRange)
    );
    assert_eq!(
        day_overview(&[], &TimeZone::UTC, first),
        Err(LocalDateOutOfRange)
    );
}

#[test]
fn the_overview_reaches_back_six_days_from_today() {
    // The earliest instant is on the second supported date, so five days
    // later the oldest day is the first supported date.
    let now = Timestamp::MIN + SignedDuration::from_hours(24 * 5);
    let result = day_overview(&[], &TimeZone::UTC, now).unwrap();
    assert_eq!(result[0].date, Date::MIN);
    assert_eq!(
        day_overview(&[], &TimeZone::UTC, now - SignedDuration::from_hours(24)),
        Err(LocalDateOutOfRange)
    );
}

#[test]
fn a_week_without_worklogs_has_seven_empty_days_oldest_first() {
    let result = overview(&[]);
    let dates: Vec<_> = result.iter().map(|day| day.date).collect();
    assert_eq!(
        dates,
        [
            "2026-11-12",
            "2026-11-13",
            "2026-11-14",
            "2026-11-15",
            "2026-11-16",
            "2026-11-17",
            "2026-11-18",
        ]
        .map(date)
    );
    for day in &result {
        assert_eq!(day.total_seconds, 0);
        assert!(day.segments.is_empty());
        assert!(day.gaps.is_empty());
        assert!(day.task_totals.is_empty());
        assert_eq!(axis(day), (8, 18));
        assert_eq!(day.first_start, None);
        assert_eq!(day.last_end, None);
        assert_eq!((day.tracked_seconds, day.untracked_seconds), (0, 0));
    }
}

#[test]
fn worklogs_land_on_their_days_and_segments_run_oldest_first() {
    let alpha = task(1, "alpha");
    let result = overview(&[
        row(
            1,
            &alpha,
            "2026-11-13T09:00:00Z",
            Some("2026-11-13T10:00:00Z"),
        ),
        row(
            2,
            &alpha,
            "2026-11-18T08:00:00Z",
            Some("2026-11-18T08:30:00Z"),
        ),
        row(
            3,
            &alpha,
            "2026-11-18T10:00:00Z",
            Some("2026-11-18T11:00:00Z"),
        ),
    ]);
    let totals: Vec<_> = result.iter().map(|day| day.total_seconds).collect();
    assert_eq!(totals, [0, 3600, 0, 0, 0, 0, 5400]);
    assert_eq!(segment_ids(&result[6]), [id(2), id(3)]);
    assert_eq!(result[6].segments[0].task, alpha);
}

#[test]
fn segments_that_start_together_keep_the_read_order() {
    let alpha = task(1, "alpha");
    let beta = task(2, "beta");
    let day = today(&[
        row(
            2,
            &beta,
            "2026-11-18T09:00:00Z",
            Some("2026-11-18T09:20:00Z"),
        ),
        row(
            1,
            &alpha,
            "2026-11-18T09:00:00Z",
            Some("2026-11-18T09:10:00Z"),
        ),
    ]);
    assert_eq!(segment_ids(&day), [id(2), id(1)]);
}

#[test]
fn a_worklog_over_midnight_counts_its_own_part_on_each_day() {
    let alpha = task(1, "alpha");
    let result = overview(&[row(
        1,
        &alpha,
        "2026-11-16T22:00:00Z",
        Some("2026-11-17T02:00:00Z"),
    )]);
    let monday = &result[4];
    let tuesday = &result[5];
    assert_eq!(monday.total_seconds, 7200);
    assert_eq!(tuesday.total_seconds, 7200);
    let before = &monday.segments[0].segment;
    let after = &tuesday.segments[0].segment;
    assert!(!before.continues_before && before.continues_after);
    assert!(after.continues_before && !after.continues_after);
    assert_eq!(monday.last_end, Some(at("2026-11-17T00:00:00Z")));
    assert_eq!(tuesday.first_start, Some(at("2026-11-17T00:00:00Z")));
    assert_eq!(axis(monday), (8, 24));
    assert_eq!(axis(tuesday), (0, 18));
    assert_eq!(totals(tuesday), [("alpha", 7200)]);
    let whole = WorklogTimes::new(at("2026-11-16T22:00:00Z"), Some(at("2026-11-17T02:00:00Z")));
    assert_eq!(monday.segments[0].worklog_times, whole);
    assert_eq!(tuesday.segments[0].worklog_times, whole);
}

#[test]
fn only_the_part_inside_the_week_counts() {
    let alpha = task(1, "alpha");
    let result = overview(&[row(
        1,
        &alpha,
        "2026-11-11T20:00:00Z",
        Some("2026-11-12T01:00:00Z"),
    )]);
    assert_eq!(result.len(), 7);
    assert_eq!(result[0].date, date("2026-11-12"));
    assert_eq!(result[0].total_seconds, 3600);
    assert!(result[0].segments[0].segment.continues_before);
}

#[test]
fn a_worklog_from_long_ago_has_segments_only_in_the_week() {
    let alpha = task(1, "alpha");
    // Splitting this worklog at every midnight since its start would make
    // about 4.4 million segments.
    let start = Timestamp::MIN;
    let worklog = Worklog::new(id(1), alpha.id(), start, Some(at("2026-11-12T01:00:00Z"))).unwrap();
    let result = overview(&[TaskWorklog {
        task: alpha.clone(),
        worklog,
    }]);
    assert_eq!(result[0].date, date("2026-11-12"));
    let segment = &result[0].segments[0].segment;
    assert_eq!(segment.start, at("2026-11-12T00:00:00Z"));
    assert_eq!(
        segment.offset_seconds,
        at("2026-11-12T00:00:00Z").duration_since(start).as_secs()
    );
    assert!(segment.continues_before && !segment.continues_after);
    assert_eq!(result[0].total_seconds, 3600);
    assert!(result[1..].iter().all(|day| day.segments.is_empty()));
}

#[test]
fn the_running_worklog_ends_now_and_counts_up_to_now() {
    let alpha = task(1, "alpha");
    let beta = task(2, "beta");
    let day = today(&[
        row(
            1,
            &alpha,
            "2026-11-18T08:00:00Z",
            Some("2026-11-18T09:00:00Z"),
        ),
        row(2, &beta, "2026-11-18T10:00:00Z", None),
    ]);
    let running = &day.segments[1].segment;
    assert!(running.running);
    assert_eq!(running.end, at("2026-11-18T12:00:00Z"));
    assert_eq!(
        day.segments[1].worklog_times,
        WorklogTimes::new(at("2026-11-18T10:00:00Z"), None)
    );
    assert_eq!(day.last_end, Some(at("2026-11-18T12:00:00Z")));
    assert_eq!(day.total_seconds, 3600 + 7200);
    assert_eq!(totals(&day), [("beta", 7200), ("alpha", 3600)]);
    assert_eq!(
        gap_bounds(&day),
        [(at("2026-11-18T09:00:00Z"), at("2026-11-18T10:00:00Z"), 3600)]
    );
}

#[test]
fn worklogs_of_archived_tasks_show_and_count() {
    let old = archived(1, "old");
    let day = today(&[row(
        1,
        &old,
        "2026-11-18T09:00:00Z",
        Some("2026-11-18T10:00:00Z"),
    )]);
    assert!(day.segments[0].task.is_archived());
    assert!(day.task_totals[0].task.is_archived());
    assert_eq!(day.total_seconds, 3600);
}

#[test]
fn gaps_of_a_minute_or_more_show_and_shorter_ones_only_count() {
    let alpha = task(1, "alpha");
    let day = today(&[
        row(
            1,
            &alpha,
            "2026-11-18T09:00:00Z",
            Some("2026-11-18T09:30:00Z"),
        ),
        row(
            2,
            &alpha,
            "2026-11-18T09:30:59Z",
            Some("2026-11-18T10:00:00Z"),
        ),
        row(
            3,
            &alpha,
            "2026-11-18T10:01:00Z",
            Some("2026-11-18T10:30:00Z"),
        ),
        row(
            4,
            &alpha,
            "2026-11-18T10:30:00Z",
            Some("2026-11-18T11:00:00Z"),
        ),
        row(
            5,
            &alpha,
            "2026-11-18T11:45:30Z",
            Some("2026-11-18T12:00:00Z"),
        ),
    ]);
    assert_eq!(
        gap_bounds(&day),
        [
            (at("2026-11-18T10:00:00Z"), at("2026-11-18T10:01:00Z"), 60),
            (at("2026-11-18T11:00:00Z"), at("2026-11-18T11:45:30Z"), 2730),
        ]
    );
    let first = &day.gaps[0];
    assert_eq!(first.start_hour, 10.0);
    assert!(
        (first.end_hour - (10.0 + 1.0 / 60.0)).abs() < 1e-12,
        "{}",
        first.end_hour
    );
    assert_eq!(day.untracked_seconds, 59 + 60 + 2730);
    assert_eq!(day.tracked_seconds, day.total_seconds);
    assert_eq!(day.first_start, Some(at("2026-11-18T09:00:00Z")));
    assert_eq!(day.last_end, Some(at("2026-11-18T12:00:00Z")));
}

#[test]
fn overlapping_worklogs_count_once_as_tracked_time() {
    let alpha = task(1, "alpha");
    let beta = task(2, "beta");
    let day = today(&[
        row(
            1,
            &alpha,
            "2026-11-18T09:00:00Z",
            Some("2026-11-18T11:00:00Z"),
        ),
        row(
            2,
            &beta,
            "2026-11-18T09:30:00Z",
            Some("2026-11-18T10:00:00Z"),
        ),
        row(
            3,
            &beta,
            "2026-11-18T10:30:00Z",
            Some("2026-11-18T11:30:00Z"),
        ),
        row(
            4,
            &alpha,
            "2026-11-18T11:40:00Z",
            Some("2026-11-18T12:00:00Z"),
        ),
    ]);
    // Beta's first worklog lies inside alpha's and its second one runs past it.
    assert_eq!(day.total_seconds, 7200 + 1800 + 3600 + 1200);
    assert_eq!(day.tracked_seconds, 3 * 3600 - 600);
    assert_eq!(day.untracked_seconds, 600);
    assert_eq!(
        gap_bounds(&day),
        [(at("2026-11-18T11:30:00Z"), at("2026-11-18T11:40:00Z"), 600)]
    );
}

#[test]
fn task_totals_sort_by_time_then_name_then_id() {
    let beta = task(1, "beta");
    let alpha = task(2, "alpha");
    let second_alpha = task(3, "alpha");
    let gamma = task(4, "gamma");
    let day = today(&[
        row(
            1,
            &second_alpha,
            "2026-11-18T06:00:00Z",
            Some("2026-11-18T07:00:00Z"),
        ),
        row(
            2,
            &beta,
            "2026-11-18T07:00:00Z",
            Some("2026-11-18T08:00:00Z"),
        ),
        row(
            3,
            &gamma,
            "2026-11-18T08:00:00Z",
            Some("2026-11-18T08:30:00Z"),
        ),
        row(
            4,
            &alpha,
            "2026-11-18T09:00:00Z",
            Some("2026-11-18T10:00:00Z"),
        ),
        row(
            5,
            &gamma,
            "2026-11-18T10:00:00Z",
            Some("2026-11-18T11:00:00Z"),
        ),
    ]);
    let ids: Vec<_> = day
        .task_totals
        .iter()
        .map(|total| (total.task.id(), total.seconds))
        .collect();
    assert_eq!(
        ids,
        [
            (gamma.id(), 5400),
            (alpha.id(), 3600),
            (second_alpha.id(), 3600),
            (beta.id(), 3600),
        ]
    );
}

fn project_seconds(day: &OverviewDay) -> Vec<(Option<ProjectId>, i64)> {
    day.project_totals
        .iter()
        .map(|total| (total.project, total.duration.as_secs()))
        .collect()
}

#[test]
fn project_totals_count_archived_tasks_and_each_day_s_part_and_put_no_project_last() {
    let acme = Some(project(1));
    let mut review = task_in(1, "Review", acme);
    assert!(review.archive(at("2026-01-02T00:00:00Z")));
    let checkout = task_in(2, "Checkout", acme);
    let inbox = task(3, "Inbox");
    let just_started = task_in(4, "Planning", Some(project(2)));
    let days = overview(&[
        row(
            1,
            &review,
            "2026-11-17T23:00:00Z",
            Some("2026-11-18T00:30:00Z"),
        ),
        row(
            2,
            &checkout,
            "2026-11-18T08:00:00Z",
            Some("2026-11-18T09:00:00Z"),
        ),
        row(
            3,
            &inbox,
            "2026-11-18T09:00:00Z",
            Some("2026-11-18T12:00:00Z"),
        ),
        row(4, &just_started, "2026-11-18T12:00:00Z", None),
    ]);
    assert_eq!(project_seconds(&days[5]), [(acme, 3600)]);
    assert_eq!(
        project_seconds(&days[6]),
        [(acme, 5400), (Some(project(2)), 0), (None, 10800)]
    );
}

proptest! {
    /// Worklogs of up to two days, so many cross midnight.
    #[test]
    fn each_day_s_project_totals_add_up_the_totals_of_their_tasks(
        worklogs in prop::collection::vec((0..6_u128, 1..9_000_i64, 1..2_900_i64), 0..12)
    ) {
        // Tasks 0 and 1 have no project, 2 and 3 are in one and 4 and 5 in another.
        let tasks: Vec<Task> = (0..6)
            .map(|tag| task_in(tag, "Task", (tag > 1).then(|| project(tag / 2))))
            .collect();
        let now = at("2026-11-18T12:00:00Z");
        let rows: Vec<TaskWorklog> = worklogs
            .iter()
            .zip(1..)
            .map(|(&(task, minutes_ago, minutes), tag)| {
                let start = now - SignedDuration::from_mins(minutes_ago);
                let end = now.min(start + SignedDuration::from_mins(minutes));
                row(tag, &tasks[task as usize], &start.to_string(), Some(&end.to_string()))
            })
            .collect();
        for day in overview(&rows) {
            for total in &day.project_totals {
                let of_tasks: i64 = day
                    .task_totals
                    .iter()
                    .filter(|part| part.task.project_id() == total.project)
                    .map(|part| part.seconds)
                    .sum();
                prop_assert_eq!(total.duration.as_secs(), of_tasks);
            }
            let sum: i64 = project_seconds(&day).iter().map(|(_, seconds)| seconds).sum();
            prop_assert_eq!(sum, day.total_seconds);
        }
    }
}

#[test]
fn the_axis_rounds_out_the_worklogs_and_covers_at_least_eight_to_eighteen() {
    let alpha = task(1, "alpha");
    let axis_of = |start: &str, end: &str| {
        axis(&today(&[row(
            1,
            &alpha,
            &format!("2026-11-18T{start}Z"),
            Some(&format!("2026-11-18T{end}Z")),
        )]))
    };
    assert_eq!(axis_of("09:00:00", "11:00:00"), (8, 18));
    assert_eq!(axis_of("07:30:00", "09:00:00"), (7, 18));
    assert_eq!(axis_of("06:00:00", "09:00:00"), (6, 18));
    assert_eq!(axis_of("10:00:00", "11:59:00"), (8, 18));
    let late = axis(
        &overview(&[row(
            1,
            &alpha,
            "2026-11-17T17:00:00Z",
            Some("2026-11-17T18:00:01Z"),
        )])[5],
    );
    assert_eq!(late, (8, 19));
    let evening = axis(
        &overview(&[row(
            1,
            &alpha,
            "2026-11-17T18:00:00Z",
            Some("2026-11-17T19:00:00Z"),
        )])[5],
    );
    assert_eq!(evening, (8, 19));
}

#[test]
fn a_daylight_saving_day_counts_its_real_length_at_clock_hours() {
    // &berlin() moved its clocks back from 03:00 to 02:00 on 25 October 2026,
    // so 01:00 to 04:00 on the clock is four hours.
    let alpha = task(1, "alpha");
    let result = day_overview(
        &[
            row(
                1,
                &alpha,
                "2026-10-24T23:00:00Z",
                Some("2026-10-25T03:00:00Z"),
            ),
            row(
                2,
                &alpha,
                "2026-10-25T04:00:00Z",
                Some("2026-10-25T05:00:00Z"),
            ),
        ],
        &berlin(),
        at("2026-10-27T12:00:00Z"),
    )
    .unwrap();
    let sunday = &result[4];
    assert_eq!(sunday.date, date("2026-10-25"));
    assert_eq!(sunday.total_seconds, 5 * 3600);
    let first = &sunday.segments[0].segment;
    assert_eq!((first.start_hour, first.end_hour), (1.0, 4.0));
    let gap = &sunday.gaps[0];
    assert_eq!(
        (gap.start_hour, gap.end_hour, gap.seconds),
        (4.0, 5.0, 3600)
    );
    assert_eq!(axis(sunday), (1, 18));
}

#[test]
fn a_gap_hour_never_falls_below_its_start() {
    // Clocks went back at 03:00, so a gap from 02:50 (summer time) to
    // 02:10 (winter time) ends at an earlier clock hour than it starts.
    let alpha = task(1, "alpha");
    let result = day_overview(
        &[
            row(
                1,
                &alpha,
                "2026-10-25T00:00:00Z",
                Some("2026-10-25T00:50:00Z"),
            ),
            row(
                2,
                &alpha,
                "2026-10-25T01:10:00Z",
                Some("2026-10-25T01:30:00Z"),
            ),
        ],
        &berlin(),
        at("2026-10-27T12:00:00Z"),
    )
    .unwrap();
    let gap = &result[4].gaps[0];
    assert_eq!(gap.seconds, 1200);
    let start = 2.0 + 50.0 / 60.0;
    assert!((gap.start_hour - start).abs() < 1e-12, "{}", gap.start_hour);
    assert_eq!(gap.end_hour, gap.start_hour);
}

#[test]
fn a_day_without_its_daylight_saving_hour_counts_its_real_length_at_clock_hours() {
    // &berlin() moved its clocks forward from 02:00 to 03:00 on 29 March 2026,
    // so 01:00 to 04:00 on the clock is two hours.
    let alpha = task(1, "alpha");
    let result = day_overview(
        &[
            row(
                1,
                &alpha,
                "2026-03-29T00:00:00Z",
                Some("2026-03-29T02:00:00Z"),
            ),
            row(
                2,
                &alpha,
                "2026-03-29T03:00:00Z",
                Some("2026-03-29T04:00:00Z"),
            ),
        ],
        &berlin(),
        at("2026-03-31T12:00:00Z"),
    )
    .unwrap();
    let sunday = &result[4];
    assert_eq!(sunday.date, date("2026-03-29"));
    assert_eq!(sunday.total_seconds, 3 * 3600);
    assert_eq!(sunday.tracked_seconds, 3 * 3600);
    let first = &sunday.segments[0].segment;
    assert_eq!((first.start_hour, first.end_hour), (1.0, 4.0));
    assert_eq!(
        gap_bounds(sunday),
        [(at("2026-03-29T02:00:00Z"), at("2026-03-29T03:00:00Z"), 3600)]
    );
    assert_eq!(
        (sunday.gaps[0].start_hour, sunday.gaps[0].end_hour),
        (4.0, 5.0)
    );
    assert_eq!(axis(sunday), (1, 18));
}

#[test]
fn tracked_time_measures_overlapping_worklogs_at_full_precision() {
    let alpha = task(1, "alpha");
    // Four worklogs of 1.1 s each, 0.2 s apart, cover 1.7 s together.
    let day = today(&[
        row(
            1,
            &alpha,
            "2026-11-18T09:00:00.0Z",
            Some("2026-11-18T09:00:01.1Z"),
        ),
        row(
            2,
            &alpha,
            "2026-11-18T09:00:00.2Z",
            Some("2026-11-18T09:00:01.3Z"),
        ),
        row(
            3,
            &alpha,
            "2026-11-18T09:00:00.4Z",
            Some("2026-11-18T09:00:01.5Z"),
        ),
        row(
            4,
            &alpha,
            "2026-11-18T09:00:00.6Z",
            Some("2026-11-18T09:00:01.7Z"),
        ),
    ]);
    assert_eq!(day.total_seconds, 4);
    assert_eq!(totals(&day), [("alpha", 4)]);
    assert_eq!((day.tracked_seconds, day.untracked_seconds), (1, 0));
    assert!(day.gaps.is_empty());
}

#[test]
fn untracked_time_is_the_rest_of_the_span_after_rounding_once() {
    let alpha = task(1, "alpha");
    // 2.5 s covered and a 0.5 s gap: the span has 3 whole seconds, of
    // which 2 are tracked, so the untracked half second counts as one.
    let day = today(&[
        row(
            1,
            &alpha,
            "2026-11-18T09:00:00.0Z",
            Some("2026-11-18T09:00:01.5Z"),
        ),
        row(
            2,
            &alpha,
            "2026-11-18T09:00:02.0Z",
            Some("2026-11-18T09:00:03.0Z"),
        ),
    ]);
    assert_eq!((day.tracked_seconds, day.untracked_seconds), (2, 1));
    assert!(day.gaps.is_empty());
}
