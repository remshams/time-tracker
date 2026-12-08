import Foundation
import XCTest
@testable import TrackerClient

private let locale = Locale(identifier: "en_GB")
private let runningID = "6f9619ff-8b86-4d01-b42d-00cf4fc964ff"
private let finishedID = "7a1c2d3e-4f50-4617-8899-aabbccddeeff"

private func utc() -> Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC")!
    return calendar
}

/// `tt_bridge_worklog_days`'s answer for these worklogs in UTC at 2026-11-18T00:05:30Z with older worklogs unloaded,
/// copied from the Rust export. The running worklog started at 23:10 the day before.
private let rustAnswer = """
    {"data":{"axis":{"endHour":24,"startHour":0},"days":[{"date":"2026-11-18","daysAgo":0,"segments":[\
    {"continuesAfter":false,"continuesBefore":true,"end":"2026-11-18T00:05:30.000000Z",\
    "endHour":0.09166666666666666,"key":"\(runningID)@2026-11-18","offsetSeconds":3000,"running":true,\
    "seconds":330,"start":"2026-11-18T00:00:00.000000Z","startHour":0.0,"worklogId":"\(runningID)"}],\
    "totalSeconds":330},{"date":"2026-11-17","daysAgo":1,"segments":[{"continuesAfter":true,\
    "continuesBefore":false,"end":"2026-11-18T00:00:00.000000Z","endHour":24.0,\
    "key":"\(runningID)@2026-11-17","offsetSeconds":0,"running":false,"seconds":3000,\
    "start":"2026-11-17T23:10:00.000000Z","startHour":23.166666666666668,"worklogId":"\(runningID)"},\
    {"continuesAfter":false,"continuesBefore":false,"end":"2026-11-17T09:30:00.000000Z","endHour":9.5,\
    "key":"\(finishedID)@2026-11-17","offsetSeconds":0,"running":false,"seconds":1800,\
    "start":"2026-11-17T09:00:00.000000Z","startHour":9.0,"worklogId":"\(finishedID)"}],"totalSeconds":null}]}}
    """

private let worklogs = [
    WorklogItem(id: runningID, taskId: "task", start: "2026-11-17T23:10:00.000Z", end: nil),
    WorklogItem(id: finishedID, taskId: "task", start: "2026-11-17T09:00:00.000Z", end: "2026-11-17T09:30:00.000Z"),
]

@MainActor
private func grouping(_ answer: String = rustAnswer) throws -> WorklogDayGrouping {
    try askWorklogRules({ _ in answer }, ["unused": true])
}

private func day(_ date: String, daysAgo: Int, total: Int? = 0, _ segments: [WorklogDayGrouping.Segment] = [])
    -> WorklogDayGrouping.Day
{
    WorklogDayGrouping.Day(date: date, daysAgo: daysAgo, totalSeconds: total, segments: segments)
}

private func segment(
    _ id: String, date: String, hours: (Double, Double) = (9, 10), seconds: Int = 3600, offset: Int = 0,
    continuesBefore: Bool = false, running: Bool = false
) -> WorklogDayGrouping.Segment {
    WorklogDayGrouping.Segment(
        worklogId: id, key: "\(id)@\(date)", startHour: hours.0, endHour: hours.1, seconds: seconds,
        offsetSeconds: offset, continuesBefore: continuesBefore, running: running)
}

final class WorklogDaysTests: XCTestCase {
    @MainActor
    private func days(
        _ grouping: WorklogDayGrouping, worklogs: [WorklogItem] = worklogs, running: String? = runningID,
        elapsed: Int? = 3330, todaySeconds: Int? = nil, today: String = "2026-11-18T00:05:30.000Z"
    ) -> WorklogDays {
        WorklogDays(
            grouping: grouping, worklogs: worklogs, runningWorklogID: running, elapsedSeconds: elapsed,
            todaySeconds: todaySeconds, today: parseTimestamp(today)!, calendar: utc(), locale: locale)
    }

    @MainActor
    func testRustAnswerBecomesNamedDaysAndRows() async throws {
        let result = days(try grouping())
        XCTAssertNil(result.failure)
        XCTAssertEqual(result.axis, WorklogHourAxis(startHour: 0, endHour: 24))
        XCTAssertEqual(result.days.map(\.id), ["2026-11-18", "2026-11-17"])
        XCTAssertEqual(result.days.map(\.title), ["Today", "Yesterday"])
        XCTAssertEqual(
            result.days.map { $0.rows.map(\.id) }, [["\(runningID)@2026-11-18"], [runningID, finishedID]],
            "A row has the worklog's ID where the worklog starts and the segment's key on later days.")
        XCTAssertEqual(result.days.map(\.totalSeconds), [330, nil])
        let today = result.days[0].rows[0]
        let yesterday = result.days[1].rows
        XCTAssertEqual(
            [today.range, yesterday[0].range, yesterday[1].range], ["23:10 – now", "23:10 – now", "9:00 – 9:30"])
        XCTAssertEqual([today.seconds, yesterday[0].seconds, yesterday[1].seconds], [330, 3000, 1800])
        XCTAssertEqual([today.isRunning, yesterday[0].isRunning], [true, false])
        XCTAssertEqual(today.startHour, 0)
        XCTAssertEqual(today.endHour, 5.5 / 60, accuracy: 1e-9)
        XCTAssertEqual([yesterday[0].startHour, yesterday[0].endHour], [23 + 10 / 60, 24])
        XCTAssertEqual(today.worklog, worklogs[0])
    }

    @MainActor
    func testRunningRowTicksWithTheElapsedSecondsMinusItsOffset() async throws {
        let later = days(try grouping(), elapsed: 3390)
        let row = later.days[0].rows[0]
        XCTAssertEqual(row.seconds, 390, "The worklog's 3390 seconds minus the 3000 before midnight.")
        XCTAssertEqual(row.endHour, 6.5 / 60, accuracy: 1e-9)
        XCTAssertEqual(later.days.map(\.totalSeconds), [390, nil], "Only the running day's total grows.")
        XCTAssertEqual(later.days[1].rows.map(\.seconds), [3000, 1800])
        XCTAssertEqual(row.duration, DurationText(seconds: 390))
        XCTAssertEqual(row.accessibilityLabel, "23:10 to now, 6 minutes, running")

        let unknown = days(try grouping(), elapsed: nil)
        XCTAssertNil(unknown.days[0].rows[0].seconds)
        XCTAssertNil(unknown.days[0].rows[0].duration)
        XCTAssertEqual(unknown.days[0].rows[0].endHour, 0, "A running row of unknown length is a moment.")
        XCTAssertEqual(unknown.days[0].totalSeconds, 0)
        XCTAssertEqual(unknown.days[0].rows[0].accessibilityLabel, "23:10 to now, running")

        XCTAssertEqual(days(try grouping(), elapsed: 2000).days[0].rows[0].seconds, 0)
        XCTAssertEqual(days(try grouping(), elapsed: 200_000).days[0].rows[0].endHour, 24, "A bar ends at midnight.")
    }

    @MainActor
    func testAnotherWorklogsElapsedSecondsLeaveTheRowAtItsGroupedLength() async throws {
        // Tracking moved to another worklog while this history still shows the worklog as running.
        let stale = days(try grouping(), running: "another-worklog", elapsed: 60)
        let row = stale.days[0].rows[0]
        XCTAssertTrue(row.isRunning)
        XCTAssertEqual(row.seconds, 330, "The row keeps the grouping's seconds instead of the other worklog's.")
        XCTAssertEqual(row.endHour, 5.5 / 60, accuracy: 1e-9)
        XCTAssertEqual(stale.days.map(\.totalSeconds), [330, nil])
        XCTAssertEqual(days(try grouping(), running: nil, elapsed: nil).days[0].rows[0].seconds, 330)
    }

    @MainActor
    func testTodaysTotalComesFromTheDailyTotals() async throws {
        let result = days(try grouping(), todaySeconds: 1000)
        XCTAssertEqual(result.days.map(\.totalSeconds), [1000, nil])
        XCTAssertEqual(result.days[0].total, DurationText(seconds: 1000))
        let older = WorklogDayGrouping(
            days: [day("2026-11-17", daysAgo: 1, total: 1800)], axis: .init(startHour: 9, endHour: 17))
        XCTAssertEqual(days(older, todaySeconds: 1000).days.map(\.totalSeconds), [1800])
    }

    @MainActor
    func testOlderDaysShowTheWeekdayAndDateAndTheYearOnlyWhenItDiffers() async {
        let grouping = WorklogDayGrouping(
            days: [
                day("2026-11-20", daysAgo: -2), day("2026-11-16", daysAgo: 2), day("2025-12-31", daysAgo: 322),
                day("not a date", daysAgo: 400),
            ],
            axis: .init(startHour: 9, endHour: 17))
        XCTAssertEqual(
            days(grouping, today: "2026-11-18T12:00:00.000Z").days.map(\.title),
            ["Fri 20 Nov", "Mon 16 Nov", "Wed, 31 Dec 2025", "not a date"])
    }

    @MainActor
    func testOlderDaysReadTheRustDatesAsGregorianInAnotherCalendar() async {
        var buddhist = Calendar(identifier: .buddhist)
        buddhist.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        let grouping = WorklogDayGrouping(
            days: [day("2026-11-16", daysAgo: 2), day("2025-12-31", daysAgo: 322)],
            axis: .init(startHour: 9, endHour: 17))
        let shown = WorklogDays(
            grouping: grouping, worklogs: [], runningWorklogID: nil, elapsedSeconds: nil, todaySeconds: nil,
            today: parseTimestamp("2026-11-18T20:00:00.000Z")!, calendar: buddhist, locale: locale)
        XCTAssertEqual(
            shown.days.map(\.title), ["Mon 16 Nov", "Wed, 31 Dec 2568 BE"],
            "The Rust dates are Gregorian; the headings and the year comparison use the user's calendar.")
    }

    @MainActor
    func testRowsSkipWorklogsTheyCannotShowAndShowABackwardsWorklogAsAMoment() async {
        let grouping = WorklogDayGrouping(
            days: [
                day(
                    "2026-11-18", daysAgo: 0, total: 0,
                    [
                        segment("missing", date: "2026-11-18"), segment("no-start", date: "2026-11-18"),
                        segment("backwards", date: "2026-11-18", hours: (8, 8), seconds: 0),
                    ])
            ],
            axis: .init(startHour: 4, endHour: 12))
        let shown = days(
            grouping,
            worklogs: [
                WorklogItem(id: "no-start", taskId: "task", start: "yesterday", end: nil),
                WorklogItem(
                    id: "backwards", taskId: "task", start: "2026-11-18T08:00:00.000Z",
                    end: "2026-11-18T07:00:00.000Z"),
            ])
        XCTAssertEqual(shown.days[0].rows.map(\.id), ["backwards"])
        XCTAssertEqual(shown.days[0].rows.map(\.range), ["8:00 – 8:00"])
        XCTAssertEqual(shown.axis, WorklogHourAxis(startHour: 4, endHour: 12))
    }

    @MainActor
    func testDayAndRowLabelsForVoiceOver() async {
        let grouping = WorklogDayGrouping(
            days: [
                day(
                    "2026-11-18", daysAgo: 0, total: 5280,
                    [segment(finishedID, date: "2026-11-18", hours: (9.2, 10.67), seconds: 5280)]),
                day("2026-11-17", daysAgo: 1, total: nil),
            ],
            axis: .init(startHour: 6, endHour: 14))
        let shown = days(
            grouping,
            worklogs: [
                WorklogItem(
                    id: finishedID, taskId: "task", start: "2026-11-18T09:12:00.000Z", end: "2026-11-18T10:40:00.000Z")
            ])
        XCTAssertEqual(shown.days[0].accessibilityLabel, "Today, 1 hour, 28 minutes")
        XCTAssertEqual(shown.days[0].rows[0].accessibilityLabel, "9:12 to 10:40, 1 hour, 28 minutes")
        XCTAssertEqual(shown.days[1].accessibilityLabel, "Yesterday", "A hidden total isn't read either.")
    }

    @MainActor
    func testUnreadableAnswersBecomeAFailure() async throws {
        XCTAssertThrowsError(try grouping(#"{"error":"Invalid time zone","kind":"general"}"#)) {
            XCTAssertEqual($0.localizedDescription, "Invalid time zone")
        }
        XCTAssertThrowsError(try grouping(#"{"data":null}"#)) {
            XCTAssertEqual($0.localizedDescription, "The tracker bridge returned an empty result.")
        }
        XCTAssertThrowsError(try grouping("{}")) {
            XCTAssertEqual($0.localizedDescription, "The tracker bridge returned an empty result.")
        }
        XCTAssertThrowsError(try grouping(#"{"data":{"days":[]}}"#)) {
            XCTAssertTrue($0.localizedDescription.hasPrefix("The tracker bridge returned an invalid result:"))
        }
        let failed = WorklogDays(failure: "Invalid time zone")
        XCTAssertEqual(failed.failure, "Invalid time zone")
        XCTAssertEqual(failed.days, [])
        XCTAssertEqual(failed.axis, WorklogHourAxis(startHour: 9, endHour: 17))
    }

    @MainActor
    func testStoresSendTheLoadedWorklogsAndAskAgainOnlyWhenTheInputsChange() async throws {
        let fixture = Fixture(reports: true, calendar: utc())
        defer { fixture.cleanup() }
        fixture.sync.setWindowVisible(true)
        // The clock starts at midnight on 1 January 2025; the running worklog started 30 seconds earlier.
        try await fixture.start(
            TaskListResources(tasks: [firstTask], active: activeWorklog),
            rows: [TaskReportTotal(taskId: firstTask.id, durationMicroseconds: 10_000_000)])
        let features = fixture.features
        features.worklogHistory.accept(
            HistoryPage(worklogs: [activeWorklog, oldWorklog], nextCursor: nil, reset: false), cursor: nil)
        fixture.advanceClock(by: 20)
        fixture.scheduler.display?.fire()
        fixture.rules.daysAnswer = FakeWorklogRules.answer(
            WorklogDayGrouping(
                days: [
                    day(
                        "2025-01-01", daysAgo: 0, total: 20,
                        [
                            segment(
                                activeWorklog.id, date: "2025-01-01", hours: (0, 20 / 3600), seconds: 20, offset: 30,
                                continuesBefore: true, running: true)
                        ])
                ],
                axis: .init(startHour: 0, endHour: 8)))
        func shown(_ taskID: String = firstTask.id) -> WorklogDays {
            WorklogDays(
                history: features.worklogHistory, tracking: features.tracking, dailyTotals: features.dailyTotals,
                taskID: taskID)
        }

        let first = shown()
        XCTAssertEqual(
            fixture.rules.dayRequests,
            [
                WorklogDaysRequest(
                    worklogs: [
                        .init(id: activeWorklog.id, start: activeWorklog.start, end: nil),
                        .init(id: oldWorklog.id, start: oldWorklog.start, end: oldWorklog.end),
                    ],
                    timeZone: utc().timeZone.identifier, now: "2025-01-01T00:00:20.000Z", hasOlder: false)
            ], "A running worklog ends where the tracking clock has reached.")
        XCTAssertEqual(first.days[0].rows.map(\.seconds), [20])
        XCTAssertEqual(
            first.days.map(\.totalSeconds), [30], "Today's total is the report's 10 seconds plus 20 running.")
        XCTAssertEqual(shown(secondTask.id).days.map(\.totalSeconds), [20], "Without a daily total, the day's own.")

        fixture.advanceClock(by: 30)
        fixture.scheduler.display?.fire()
        XCTAssertEqual(shown().days[0].rows.map(\.seconds), [50], "The row ticks between two groupings.")
        XCTAssertEqual(fixture.rules.dayRequests.count, 1, "The same minute reuses the grouping.")

        fixture.advanceClock(by: 10)
        fixture.scheduler.display?.fire()
        _ = shown()
        XCTAssertEqual(
            fixture.rules.dayRequests.map(\.now).last, "2025-01-01T00:01:00.000Z", "A new minute asks again.")
        features.worklogHistory.accept(
            HistoryPage(worklogs: [activeWorklog, oldWorklog], nextCursor: "older", reset: false), cursor: nil)
        _ = shown()
        XCTAssertEqual(fixture.rules.dayRequests.map(\.hasOlder), [false, false, true])
        features.worklogHistory.accept(
            HistoryPage(worklogs: [activeWorklog], nextCursor: "older", reset: false), cursor: nil)
        _ = shown()
        XCTAssertEqual(fixture.rules.dayRequests.last?.worklogs.map(\.id), [activeWorklog.id])
        XCTAssertEqual(fixture.rules.dayRequests.count, 4)
        var berlin = utc()
        berlin.timeZone = TimeZone(identifier: "Europe/Berlin")!
        _ = features.worklogHistory.dayGrouping(runningEnd: nil, timeZone: berlin.timeZone)
        XCTAssertEqual(fixture.rules.dayRequests.last?.timeZone, "Europe/Berlin")
        XCTAssertEqual(fixture.rules.dayRequests.last?.now, "2025-01-01T00:01:00.000Z", "Without a running end, now.")
    }

    @MainActor
    func testAGroupingThatRunsUpToMidnightIsAskedForAgainInTheSameMinute() async throws {
        let fixture = Fixture(calendar: utc())
        defer { fixture.cleanup() }
        let history = fixture.features.worklogHistory
        let midnight = parseTimestamp("2026-11-18T00:00:00.000Z")!
        // At midnight itself, the running worklog has no part on the new day yet.
        fixture.rules.daysAnswer = FakeWorklogRules.answer(
            WorklogDayGrouping(
                days: [
                    day(
                        "2026-11-17", daysAgo: 1, total: 3000,
                        [
                            segment(
                                runningID, date: "2026-11-17", hours: (23 + 10 / 60, 24), seconds: 3000, running: true)
                        ])
                ],
                axis: .init(startHour: 0, endHour: 24)))
        _ = history.dayGrouping(runningEnd: midnight, timeZone: utc().timeZone)
        _ = history.dayGrouping(runningEnd: midnight.addingTimeInterval(1), timeZone: utc().timeZone)
        XCTAssertEqual(
            fixture.rules.dayRequests.map(\.now), ["2026-11-18T00:00:00.000Z", "2026-11-18T00:00:01.000Z"],
            "A running part that ends at midnight doesn't carry on into the next day.")

        fixture.rules.daysAnswer = FakeWorklogRules.answer(
            WorklogDayGrouping(
                days: [
                    day(
                        "2026-11-18", daysAgo: 0, total: 2,
                        [segment(runningID, date: "2026-11-18", hours: (0, 2 / 3600), seconds: 2, running: true)]),
                    day(
                        "2026-11-17", daysAgo: 1, total: 3000,
                        [segment(runningID, date: "2026-11-17", hours: (23 + 10 / 60, 24), seconds: 3000)]),
                ],
                axis: .init(startHour: 0, endHour: 24)))
        _ = history.dayGrouping(runningEnd: midnight.addingTimeInterval(2), timeZone: utc().timeZone)
        _ = history.dayGrouping(runningEnd: midnight.addingTimeInterval(3), timeZone: utc().timeZone)
        XCTAssertEqual(
            fixture.rules.dayRequests.count, 3,
            "A running part before midnight reuses the grouping, even next to a finished part that ends at midnight.")
    }

    @MainActor
    func testFailedGroupingShowsTheBridgeError() async throws {
        let fixture = Fixture(calendar: utc())
        defer { fixture.cleanup() }
        let features = fixture.features
        fixture.rules.daysAnswer = #"{"error":"Invalid time zone","kind":"general"}"#
        let shown = WorklogDays(
            history: features.worklogHistory, tracking: features.tracking, dailyTotals: features.dailyTotals,
            taskID: firstTask.id)
        XCTAssertEqual(shown.failure, "Invalid time zone")
        XCTAssertEqual(shown.days, [])
    }

    @MainActor
    func testAnotherTasksRunningWorklogDoesNotShowAnEmptyDailyTotal() async throws {
        let fixture = Fixture(reports: true, calendar: utc())
        defer { fixture.cleanup() }
        fixture.sync.setWindowVisible(true)
        // The first task runs. The report has no time for the second task, although its history has a worklog today.
        try await fixture.start(
            TaskListResources(tasks: [firstTask, secondTask], active: activeWorklog),
            rows: [TaskReportTotal(taskId: secondTask.id, durationMicroseconds: 0)])
        let features = fixture.features
        fixture.rules.daysAnswer = FakeWorklogRules.answer(
            WorklogDayGrouping(
                days: [day("2025-01-01", daysAgo: 0, total: 60, [segment("worklog-today", date: "2025-01-01")])],
                axis: .init(startHour: 0, endHour: 8)))
        features.worklogHistory.accept(
            HistoryPage(
                worklogs: [
                    WorklogItem(
                        id: "worklog-today", taskId: secondTask.id, start: "2025-01-01T00:02:00.000Z",
                        end: "2025-01-01T00:03:00.000Z")
                ], nextCursor: nil, reset: false), cursor: nil)
        let shown = WorklogDays(
            history: features.worklogHistory, tracking: features.tracking, dailyTotals: features.dailyTotals,
            taskID: secondTask.id)
        XCTAssertEqual(
            shown.days.map(\.totalSeconds), [60],
            "A task that doesn't run and has no time in the report shows the sum of its rows.")
    }

    @MainActor
    func testRequestsUseTheKeysTheRustExportsAccept() async throws {
        func keys(_ value: some Encodable) throws -> Set<String> {
            let object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(value)) as? [String: Any]
            return Set(object?.keys.map { $0 } ?? [])
        }
        // The Rust requests deny unknown fields, so a renamed key here fails every call.
        XCTAssertEqual(
            try keys(WorklogDaysRequest(worklogs: [], timeZone: "UTC", now: "now", hasOlder: true)),
            ["worklogs", "timeZone", "now", "hasOlder"])
        XCTAssertEqual(
            try keys(WorklogDaysRequest.Worklog(id: "id", start: "start", end: "end")), ["id", "start", "end"])
        XCTAssertEqual(
            try keys(
                WorklogCorrectionPreviewRequest(
                    originalStart: "a", originalEnd: "b", start: .init(at: "c"), end: .init(at: "d"), timeZone: "UTC",
                    now: "e")),
            ["originalStart", "originalEnd", "start", "end", "timeZone", "now"])
        XCTAssertEqual(try keys(WorklogCorrectionPreviewRequest.Instant(at: "c")), ["at"])
    }
}
