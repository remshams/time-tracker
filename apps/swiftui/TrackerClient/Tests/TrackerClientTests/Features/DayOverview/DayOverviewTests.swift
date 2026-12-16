import Foundation
import XCTest
@testable import TrackerClient

/// The 7 dates of the overview at the fixture clock's start, 2025-01-01 01:00 in Berlin.
private let week = ["2024-12-26", "2024-12-27", "2024-12-28", "2024-12-29", "2024-12-30", "2024-12-31", "2025-01-01"]
private let nextWeek = Array(week.dropFirst()) + ["2025-01-02"]
private let resources = TaskListResources(tasks: [firstTask, secondTask], active: nil)

private func segment(_ worklogID: String, on date: String, running: Bool = false) -> DayOverviewSegment {
    DayOverviewSegment(
        worklogId: worklogID, key: "\(worklogID)@\(date)", taskId: firstTask.id, taskName: firstTask.name,
        taskArchived: false, start: "\(date)T08:00:00.000000Z", end: "\(date)T09:00:00.000000Z",
        worklogStart: "\(date)T08:00:00.000000Z", worklogEnd: running ? nil : "\(date)T09:00:00.000000Z", startHour: 9,
        endHour: 10, seconds: 3600, offsetSeconds: 0, continuesBefore: false, continuesAfter: false, running: running)
}

private func day(_ date: String, segments: [DayOverviewSegment] = []) -> DayOverviewDay {
    let seconds = segments.reduce(0) { $0 + $1.seconds }
    return DayOverviewDay(
        date: date, totalSeconds: seconds, trackedSeconds: seconds, untrackedSeconds: 0,
        firstStart: segments.first?.start, lastEnd: segments.last?.end,
        axis: DayOverviewAxis(startHour: 8, endHour: 18), segments: segments, gaps: [],
        taskTotals: seconds == 0
            ? []
            : [
                DayOverviewTaskTotal(
                    taskId: firstTask.id, taskName: firstTask.name, taskArchived: false, seconds: seconds)
            ])
}

/// The overview for `dates`, with the given worklogs on their days.
private func overview(_ dates: [String] = week, worklogs: [String: [String]] = [:]) -> DayOverview {
    DayOverview(days: dates.map { date in day(date, segments: (worklogs[date] ?? []).map { segment($0, on: date) }) })
}

private var berlin: Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "Europe/Berlin")!
    return calendar
}

final class DayOverviewTests: XCTestCase {
    @MainActor
    private func fixture() -> Fixture { Fixture(calendar: berlin) }

    /// Starts the fixture with `start` and shows the window, so that selecting the overview loads it.
    @MainActor
    private func showWindow(_ fixture: Fixture, _ start: TaskListResources = resources) async throws {
        try await fixture.start(start)
        fixture.sync.setWindowVisible(true)
        let refresh = try await fixture.client.next()
        XCTAssertEqual(refresh.operation, .refresh(fixture.features.connection.settings))
        refresh.succeed(start)
        try await fixture.settled()
    }

    @MainActor
    private func nextLoad(_ fixture: Fixture, file: StaticString = #filePath, line: UInt = #line) async throws
        -> FakeClient.Request
    {
        let request = try await fixture.client.next(file: file, line: line)
        guard case .dayOverview = request.operation else {
            XCTFail("Expected a day overview read, got \(request.operation).", file: file, line: line)
            throw TestTimeout(description: "Unexpected request \(request.operation).")
        }
        return request
    }

    @MainActor
    private func answer(_ fixture: Fixture, _ request: FakeClient.Request, with reply: DayOverview) async throws {
        try await fixture.update("the overview reply") {
            request.succeed(reply)
        } until: {
            fixture.features.dayOverview.days == reply.days
        }
    }

    /// Shows the window, selects the overview and answers its first load with `reply`.
    @MainActor
    private func open(
        _ fixture: Fixture, _ start: TaskListResources = resources, reply: DayOverview = overview()
    ) async throws {
        try await showWindow(fixture, start)
        fixture.features.navigation.showDayOverview()
        try await answer(fixture, try await nextLoad(fixture), with: reply)
    }

    @MainActor
    private func minuteTimer(_ fixture: Fixture) -> ScheduledAction? {
        fixture.scheduler.active.last { $0.repeating && $0.delay == 60 }
    }

    @MainActor
    private func midnightTimers(_ fixture: Fixture) -> [ScheduledAction] {
        fixture.scheduler.active.filter { !$0.repeating && $0.tolerance == 0 }
    }

    /// Takes the overview read and the task list refresh that showing the window sends, in either order, answers the
    /// refresh with `taskList` and returns the read.
    @MainActor
    private func loadAndRefresh(_ fixture: Fixture, taskList: TaskListResources = resources) async throws
        -> FakeClient.Request
    {
        let first = try await fixture.client.next()
        let second = try await fixture.client.next()
        let (load, refresh) =
            first.operation == .refresh(fixture.features.connection.settings)
            ? (second, first) : (first, second)
        XCTAssertEqual(refresh.operation, .refresh(fixture.features.connection.settings))
        guard case .dayOverview = load.operation else {
            XCTFail("Expected a day overview read, got \(load.operation).")
            throw TestTimeout(description: "Unexpected request \(load.operation).")
        }
        refresh.succeed(taskList)
        return load
    }

    // MARK: - Loading

    @MainActor
    func testSelectingTheOverviewLoadsItInTheCalendarsTimeZoneAndShowsToday() async throws {
        let fixture = fixture()
        defer { fixture.cleanup() }
        try await showWindow(fixture)
        let overviewStore = fixture.features.dayOverview
        XCTAssertNil(overviewStore.selectedDay)
        XCTAssertFalse(overviewStore.isLoading)

        fixture.features.navigation.showDayOverview()
        let load = try await nextLoad(fixture)
        XCTAssertEqual(
            load.operation, .dayOverview(timeZone: "Europe/Berlin", now: formatTimestamp(fixture.clock.now)))
        XCTAssertTrue(overviewStore.isLoading)
        try await answer(fixture, load, with: overview())

        XCTAssertFalse(overviewStore.isLoading)
        XCTAssertEqual(overviewStore.days.map(\.date), week)
        XCTAssertEqual(overviewStore.selectedDay?.date, "2025-01-01")
        XCTAssertTrue(overviewStore.isTodaySelected)
        XCTAssertTrue(overviewStore.canSelectPreviousDay)
        XCTAssertFalse(overviewStore.canSelectNextDay)
        XCTAssertFalse(fixture.client.hasPendingRequests)
    }

    @MainActor
    func testTheOverviewLoadsOnlyWhileTheWindowShowsItAndLoadsAgainWhenTheWindowReturns() async throws {
        let fixture = fixture()
        defer { fixture.cleanup() }
        try await fixture.start(resources)

        fixture.features.navigation.showDayOverview()
        try await fixture.settled()
        XCTAssertFalse(fixture.client.operations.contains { if case .dayOverview = $0 { true } else { false } })

        fixture.sync.setWindowVisible(true)
        try await answer(fixture, try await loadAndRefresh(fixture), with: overview())

        fixture.sync.setWindowVisible(false)
        fixture.sync.setWindowVisible(false)
        try await fixture.settled()
        XCTAssertFalse(fixture.client.hasPendingRequests)
        fixture.sync.setWindowVisible(true)
        try await answer(fixture, try await loadAndRefresh(fixture), with: overview(worklogs: ["2025-01-01": ["w1"]]))

        fixture.features.navigation.showTask(id: firstTask.id)
        let history = try await fixture.client.next()
        XCTAssertEqual(history.operation, .history(task: firstTask.id, cursor: nil))
        history.succeed(emptyPage)
        try await fixture.settled()
        fixture.features.dayOverview.reload()
        try await fixture.settled()
        XCTAssertFalse(fixture.client.hasPendingRequests, "A hidden overview doesn't load.")
    }

    @MainActor
    func testOnlyTheFirstReplyAfterTheUserOpensTheOverviewCountsAsAnOpening() async throws {
        let fixture = fixture()
        defer { fixture.cleanup() }
        let overviewStore = fixture.features.dayOverview
        try await open(fixture)
        XCTAssertEqual(overviewStore.answeredOpenings, 1)

        overviewStore.reload()
        try await answer(fixture, try await nextLoad(fixture), with: overview(worklogs: ["2025-01-01": ["w1"]]))
        fixture.sync.setWindowVisible(false)
        try await fixture.settled()
        fixture.sync.setWindowVisible(true)
        try await answer(
            fixture, try await loadAndRefresh(fixture), with: overview(worklogs: ["2025-01-01": ["w1", "w2"]]))
        XCTAssertEqual(overviewStore.answeredOpenings, 1, "A reload and a returning window keep the scroll position.")

        fixture.features.navigation.showTask(id: firstTask.id)
        try await fixture.client.next().succeed(emptyPage)
        try await fixture.settled()
        fixture.features.navigation.showDayOverview()
        let failing = try await nextLoad(fixture)
        try await fixture.update("the failed load") {
            failing.fail(BridgeFailure(message: "The overview failed."))
        } until: {
            overviewStore.error != nil
        }
        XCTAssertEqual(overviewStore.answeredOpenings, 1, "The kept days show until new ones load.")
        overviewStore.retry()
        try await answer(
            fixture, try await nextLoad(fixture), with: overview(worklogs: ["2025-01-01": ["w1", "w2", "w3"]]))
        XCTAssertEqual(overviewStore.answeredOpenings, 2)
    }

    @MainActor
    func testNothingLoadsBeforeTheFirstTaskListConfirmsTheConnection() async throws {
        let fixture = fixture()
        defer { fixture.cleanup() }
        fixture.features.navigation.showDayOverview()
        fixture.sync.setWindowVisible(true)
        fixture.sync.start()
        let open = try await fixture.client.next()
        XCTAssertEqual(open.operation, .open(.local))
        for _ in 0..<5 { await Task.yield() }
        XCTAssertEqual(fixture.client.operations, [.open(.local)])

        open.succeed(resources)
        let load = try await nextLoad(fixture)
        try await answer(fixture, load, with: overview())
        XCTAssertEqual(fixture.features.dayOverview.selectedDay?.date, "2025-01-01")
    }

    @MainActor
    func testSleepStopsTheOverviewAndWakeLoadsItAgain() async throws {
        let fixture = fixture()
        defer { fixture.cleanup() }
        let running = TaskListResources(tasks: [firstTask, secondTask], active: activeWorklog)
        try await open(fixture, running)
        XCTAssertNotNil(minuteTimer(fixture))

        fixture.sync.sleep()
        XCTAssertNil(minuteTimer(fixture))
        fixture.sync.wake()
        let load = try await loadAndRefresh(fixture, taskList: running)
        try await answer(fixture, load, with: overview(worklogs: ["2025-01-01": ["w1"]]))
        XCTAssertNotNil(minuteTimer(fixture))
    }

    // MARK: - Days

    @MainActor
    func testSteppingThroughTheDaysStopsAtBothEndsAndLoadsEachDay() async throws {
        let fixture = fixture()
        defer { fixture.cleanup() }
        try await open(fixture)
        let overviewStore = fixture.features.dayOverview

        for expected in week.reversed().dropFirst() {
            overviewStore.selectPreviousDay()
            XCTAssertEqual(overviewStore.selectedDay?.date, expected)
            try await answer(fixture, try await nextLoad(fixture), with: overview())
        }
        XCTAssertFalse(overviewStore.canSelectPreviousDay)
        XCTAssertTrue(overviewStore.canSelectNextDay)
        XCTAssertFalse(overviewStore.isTodaySelected)
        overviewStore.selectPreviousDay()
        try await fixture.settled()
        XCTAssertEqual(overviewStore.selectedDay?.date, week[0])
        XCTAssertFalse(fixture.client.hasPendingRequests, "Stepping past the oldest day loads nothing.")

        overviewStore.selectNextDay()
        XCTAssertEqual(overviewStore.selectedDay?.date, week[1])
        try await answer(fixture, try await nextLoad(fixture), with: overview())
        overviewStore.selectToday()
        XCTAssertEqual(overviewStore.selectedDay?.date, week[6])
        XCTAssertTrue(overviewStore.isTodaySelected)
        try await answer(fixture, try await nextLoad(fixture), with: overview())

        overviewStore.selectNextDay()
        overviewStore.selectToday()
        overviewStore.selectDay("2024-12-01")
        try await fixture.settled()
        XCTAssertEqual(overviewStore.selectedDay?.date, week[6])
        XCTAssertFalse(fixture.client.hasPendingRequests, "Today has no next day.")

        overviewStore.selectDay(week[3])
        XCTAssertEqual(overviewStore.selectedDay?.date, week[3])
        XCTAssertTrue(overviewStore.canSelectPreviousDay)
        XCTAssertTrue(overviewStore.canSelectNextDay)
        try await answer(fixture, try await nextLoad(fixture), with: overview())
        overviewStore.selectDay(week[6])
        XCTAssertTrue(overviewStore.isTodaySelected)
        try await answer(fixture, try await nextLoad(fixture), with: overview())
    }

    @MainActor
    func testChangingTheDayClearsTheSelectedWorklog() async throws {
        let fixture = fixture()
        defer { fixture.cleanup() }
        let worklogs = ["2025-01-01": ["today"], "2024-12-31": ["yesterday"]]
        try await open(fixture, reply: overview(worklogs: worklogs))
        let overviewStore = fixture.features.dayOverview

        overviewStore.selectWorklog("yesterday")
        XCTAssertNil(overviewStore.selectedWorklogID, "A worklog without a part on the day can't be selected.")
        overviewStore.selectWorklog("today")
        XCTAssertEqual(overviewStore.selectedWorklogID, "today")

        try await answer(fixture, try await reloadAfterWrite(fixture), with: overview(worklogs: worklogs))
        XCTAssertEqual(overviewStore.selectedWorklogID, "today", "A reload keeps a worklog that is still on the day.")

        overviewStore.selectPreviousDay()
        XCTAssertNil(overviewStore.selectedWorklogID)
        try await answer(fixture, try await nextLoad(fixture), with: overview(worklogs: worklogs))
        overviewStore.selectWorklog("yesterday")
        XCTAssertEqual(overviewStore.selectedWorklogID, "yesterday")
        overviewStore.selectWorklog(nil)
        XCTAssertNil(overviewStore.selectedWorklogID)

        overviewStore.selectWorklog("yesterday")
        try await answer(fixture, try await reloadAfterWrite(fixture), with: overview())
        XCTAssertNil(overviewStore.selectedWorklogID, "A reload drops a worklog that left the day.")
    }

    @MainActor
    func testTheArrowKeysStepThroughTheDaysWorklogsAndStopAtBothEnds() async throws {
        let fixture = fixture()
        defer { fixture.cleanup() }
        let worklogs = ["2025-01-01": ["first", "second", "third"]]
        try await open(fixture, reply: overview(worklogs: worklogs))
        let overviewStore = fixture.features.dayOverview
        XCTAssertNil(overviewStore.selectedSegment)

        overviewStore.selectAdjacentWorklog(by: 1)
        XCTAssertEqual(
            overviewStore.selectedWorklogID, "first", "A step forward without a selection starts at the top.")
        overviewStore.selectAdjacentWorklog(by: 1)
        overviewStore.selectAdjacentWorklog(by: 1)
        XCTAssertEqual(overviewStore.selectedWorklogID, "third")
        overviewStore.selectAdjacentWorklog(by: 1)
        XCTAssertEqual(overviewStore.selectedWorklogID, "third", "The last worklog stays selected.")
        overviewStore.selectAdjacentWorklog(by: -1)
        XCTAssertEqual(overviewStore.selectedSegment?.key, "second@2025-01-01")
        overviewStore.selectAdjacentWorklog(by: -5)
        XCTAssertEqual(overviewStore.selectedWorklogID, "first", "The first worklog stays selected.")

        overviewStore.selectWorklog(nil)
        overviewStore.selectAdjacentWorklog(by: 0)
        XCTAssertNil(overviewStore.selectedWorklogID, "A step of zero selects nothing.")
        overviewStore.selectAdjacentWorklog(by: -1)
        XCTAssertEqual(
            overviewStore.selectedWorklogID, "third", "A step back without a selection starts at the bottom.")

        overviewStore.selectPreviousDay()
        overviewStore.selectAdjacentWorklog(by: 1)
        XCTAssertNil(overviewStore.selectedWorklogID, "A day without worklogs has nothing to select.")
        XCTAssertNil(overviewStore.selectedSegment)
        try await answer(fixture, try await nextLoad(fixture), with: overview(worklogs: worklogs))
    }

    @MainActor
    func testTheDialogsOpenTheSelectedWorklogWithItsWholeTimes() async throws {
        let fixture = fixture()
        defer { fixture.cleanup() }
        // The worklog ran from 22:30:00.123456 on New Year's Eve to 0:40 in Berlin; today shows its part after midnight.
        let overnight = WorklogItem(
            id: "overnight", taskId: firstTask.id, start: "2024-12-31T21:30:00.123456Z",
            end: "2024-12-31T23:40:00.000000Z")
        let running = TaskListResources(tasks: [firstTask, secondTask], active: activeWorklog)
        let today = day(
            "2025-01-01",
            segments: [
                DayOverviewSegment(
                    worklogId: overnight.id, key: "overnight@2025-01-01", taskId: firstTask.id,
                    taskName: firstTask.name, taskArchived: false, start: "2024-12-31T23:00:00.000000Z",
                    end: "2024-12-31T23:40:00.000000Z", worklogStart: overnight.start, worklogEnd: overnight.end,
                    startHour: 0, endHour: 0.67, seconds: 2400, offsetSeconds: 5399, continuesBefore: true,
                    continuesAfter: false, running: false),
                DayOverviewSegment(
                    worklogId: activeWorklog.id, key: "\(activeWorklog.id)@2025-01-01", taskId: firstTask.id,
                    taskName: firstTask.name, taskArchived: false, start: activeWorklog.start,
                    end: "2025-01-01T00:00:00.000000Z", worklogStart: activeWorklog.start, worklogEnd: nil,
                    startHour: 0.99, endHour: 1, seconds: 30, offsetSeconds: 0, continuesBefore: false,
                    continuesAfter: false, running: true),
            ])
        try await open(fixture, running, reply: DayOverview(days: week.dropLast().map { day($0) } + [today]))
        let overviewStore = fixture.features.dayOverview

        overviewStore.selectWorklog(overnight.id)
        let selected = try XCTUnwrap(overviewStore.selectedSegment?.worklog)
        XCTAssertEqual(selected, overnight)
        fixture.worklogCorrection.open(worklog: selected)
        XCTAssertEqual(fixture.worklogCorrection.original, overnight)
        fixture.worklogCorrection.cancel()
        fixture.worklogSplit.open(worklog: selected)
        XCTAssertEqual(fixture.worklogSplit.original, overnight)
        fixture.worklogSplit.cancel()
        fixture.worklogMove.open(worklog: selected)
        XCTAssertEqual(fixture.worklogMove.original, overnight)
        try await fixture.client.next().candidates([])
        fixture.worklogMove.cancel()
        fixture.worklogDeletion.open(worklog: selected)
        XCTAssertEqual(fixture.worklogDeletion.taskName, firstTask.name)
        fixture.worklogDeletion.submit()
        let deletion = try await fixture.client.next()
        XCTAssertEqual(deletion.operation, .delete(expected: overnight), "The write expects the uncut times.")
        deletion.deleted(worklog: overnight)
        let refresh = try await fixture.client.next()
        refresh.succeed(running)
        try await answer(fixture, try await nextLoad(fixture), with: overview(worklogs: ["2025-01-01": ["w1"]]))
        XCTAssertNil(overviewStore.selectedWorklogID, "The deleted worklog left the day.")
    }

    @MainActor
    func testTheRunningWorklogOpensEveryDialogButTheDeletion() async throws {
        let fixture = fixture()
        defer { fixture.cleanup() }
        let running = TaskListResources(tasks: [firstTask, secondTask], active: activeWorklog)
        let segment = DayOverviewSegment(
            worklogId: activeWorklog.id, key: "\(activeWorklog.id)@2025-01-01", taskId: firstTask.id,
            taskName: firstTask.name, taskArchived: false, start: activeWorklog.start,
            end: "2025-01-01T00:00:00.000000Z", worklogStart: activeWorklog.start, worklogEnd: nil, startHour: 0.99,
            endHour: 1, seconds: 30, offsetSeconds: 0, continuesBefore: false, continuesAfter: false, running: true)
        try await open(
            fixture, running,
            reply: DayOverview(days: week.dropLast().map { day($0) } + [day(week[6], segments: [segment])]))
        let overviewStore = fixture.features.dayOverview
        overviewStore.selectAdjacentWorklog(by: 1)
        let worklog = try XCTUnwrap(overviewStore.selectedSegment?.worklog)
        XCTAssertEqual(worklog, activeWorklog)

        fixture.worklogDeletion.open(worklog: worklog)
        XCTAssertFalse(fixture.worklogDeletion.isPresented, "A running worklog can't be deleted.")
        fixture.worklogCorrection.open(worklog: worklog)
        XCTAssertEqual(fixture.worklogCorrection.original, activeWorklog)
        fixture.worklogCorrection.cancel()
        fixture.worklogSplit.open(worklog: worklog)
        XCTAssertEqual(fixture.worklogSplit.original, activeWorklog)
        fixture.worklogSplit.cancel()
        fixture.worklogMove.open(worklog: worklog)
        XCTAssertEqual(fixture.worklogMove.original, activeWorklog)
        try await fixture.client.next().candidates([])
        fixture.worklogMove.cancel()
    }

    /// Runs the reload that follows a worklog write and returns its overview read.
    @MainActor
    private func reloadAfterWrite(_ fixture: Fixture) async throws -> FakeClient.Request {
        let reloading = Task { await fixture.sync.reloadAfterWorklogWrite() }
        let refresh = try await fixture.client.next()
        XCTAssertEqual(refresh.operation, .refresh(fixture.features.connection.settings))
        refresh.succeed(resources)
        try await fixture.taskValue(reloading)
        return try await nextLoad(fixture)
    }

    @MainActor
    func testMidnightMovesTodayForwardAndKeepsAnEarlierDayWithinTheWeek() async throws {
        let fixture = fixture()
        defer { fixture.cleanup() }
        try await open(fixture)
        let overviewStore = fixture.features.dayOverview
        let midnight = try XCTUnwrap(midnightTimers(fixture).last)
        // 01:00 in Berlin; the next local day starts 23 hours later.
        XCTAssertEqual(midnight.delay, 23 * 3600)

        fixture.advanceClock(by: 23 * 3600)
        midnight.fire()
        let load = try await nextLoad(fixture)
        XCTAssertEqual(load.operation, .dayOverview(timeZone: "Europe/Berlin", now: formatTimestamp(fixture.clock.now)))
        try await answer(fixture, load, with: overview(nextWeek))
        XCTAssertEqual(overviewStore.selectedDay?.date, "2025-01-02")
        XCTAssertTrue(overviewStore.isTodaySelected)
        XCTAssertEqual(midnightTimers(fixture).map(\.delay), [24 * 3600])

        overviewStore.selectDay(nextWeek[3])
        try await answer(fixture, try await nextLoad(fixture), with: overview(nextWeek))
        overviewStore.selectDay(nextWeek[0])
        try await answer(fixture, try await nextLoad(fixture), with: overview(nextWeek))
        let later = Array(nextWeek.dropFirst()) + ["2025-01-03"]
        overviewStore.reload()
        try await answer(fixture, try await nextLoad(fixture), with: overview(later))
        XCTAssertEqual(overviewStore.selectedDay?.date, later[0], "The oldest day moves to the new oldest one.")
        XCTAssertFalse(overviewStore.canSelectPreviousDay)
        XCTAssertFalse(overviewStore.isTodaySelected)
    }

    @MainActor
    func testAPinnedDayThatBecomesTodayFollowsToday() async throws {
        let fixture = fixture()
        defer { fixture.cleanup() }
        try await open(fixture)
        let overviewStore = fixture.features.dayOverview
        overviewStore.selectDay(week[5])
        try await answer(fixture, try await nextLoad(fixture), with: overview(week))
        XCTAssertFalse(overviewStore.isTodaySelected)

        // The clock went back a day, so the pinned day is the reply's today.
        let earlier = ["2024-12-25"] + Array(week.dropLast())
        overviewStore.reload()
        try await answer(fixture, try await nextLoad(fixture), with: overview(earlier))
        XCTAssertEqual(overviewStore.selectedDay?.date, week[5])
        XCTAssertTrue(overviewStore.isTodaySelected, "Today and its button agree again.")
        XCTAssertFalse(overviewStore.canSelectNextDay)

        overviewStore.reload()
        try await answer(fixture, try await nextLoad(fixture), with: overview(week))
        XCTAssertEqual(overviewStore.selectedDay?.date, week[6], "Today moves on with the dates.")
    }

    @MainActor
    func testATaskListOnAnotherLocalDayReloadsAndReschedulesMidnight() async throws {
        let fixture = fixture()
        defer { fixture.cleanup() }
        try await open(fixture)
        fixture.scheduler.poll?.fire()
        try await fixture.client.next().succeed(resources)
        try await fixture.settled()
        XCTAssertFalse(fixture.client.hasPendingRequests, "A task list on the same day doesn't load the overview.")

        // The clock moved past midnight without the timer, as after a time zone change.
        fixture.advanceClock(by: 24 * 3600)
        fixture.scheduler.poll?.fire()
        try await fixture.client.next().succeed(resources)
        try await answer(fixture, try await nextLoad(fixture), with: overview(nextWeek))
        XCTAssertEqual(fixture.features.dayOverview.selectedDay?.date, "2025-01-02")
        XCTAssertEqual(midnightTimers(fixture).map(\.delay), [23 * 3600])
    }

    @MainActor
    func testTheMidnightTimerRunsOnlyWhileTheOverviewShows() async throws {
        let fixture = fixture()
        defer { fixture.cleanup() }
        try await open(fixture)
        XCTAssertEqual(midnightTimers(fixture).count, 1)

        fixture.sync.setWindowVisible(false)
        XCTAssertTrue(midnightTimers(fixture).isEmpty)
    }

    // MARK: - Live values

    @MainActor
    func testTheOverviewReloadsEachMinuteOnlyWhileTrackingRunsAndTheOverviewShows() async throws {
        let fixture = fixture()
        defer { fixture.cleanup() }
        try await open(fixture)
        XCTAssertNil(minuteTimer(fixture), "Without a running worklog, nothing changes from minute to minute.")

        let running = TaskListResources(tasks: [firstTask, secondTask], active: activeWorklog)
        fixture.scheduler.poll?.fire()
        let poll = try await fixture.client.next()
        poll.succeed(running)
        try await answer(fixture, try await nextLoad(fixture), with: overview(worklogs: ["2025-01-01": ["w1"]]))
        let timer = try XCTUnwrap(minuteTimer(fixture))
        XCTAssertEqual(timer.tolerance, 5)

        fixture.advanceClock(by: 60)
        timer.fire()
        let tick = try await nextLoad(fixture)
        XCTAssertEqual(tick.operation, .dayOverview(timeZone: "Europe/Berlin", now: formatTimestamp(fixture.clock.now)))
        try await answer(fixture, tick, with: overview())

        fixture.sync.setWindowVisible(false)
        XCTAssertNil(minuteTimer(fixture), "A hidden window stops the reloads.")
        fixture.sync.setWindowVisible(true)
        let shown = try await loadAndRefresh(fixture, taskList: running)
        try await answer(fixture, shown, with: overview(worklogs: ["2025-01-01": ["w1"]]))
        XCTAssertNotNil(minuteTimer(fixture))

        fixture.features.navigation.showTask(id: secondTask.id)
        let secondHistory = try await fixture.client.next()
        XCTAssertNil(minuteTimer(fixture), "Leaving the overview stops the reloads.")
        secondHistory.succeed(emptyPage)
        try await fixture.settled()
    }

    @MainActor
    func testTrackingThatStopsEndsTheMinuteReloadsAndReloadsTheOverview() async throws {
        let fixture = fixture()
        defer { fixture.cleanup() }
        let running = TaskListResources(tasks: [firstTask, secondTask], active: activeWorklog)
        try await open(fixture, running, reply: overview(worklogs: ["2025-01-01": ["w1"]]))
        XCTAssertNotNil(minuteTimer(fixture))

        fixture.scheduler.poll?.fire()
        let poll = try await fixture.client.next()
        poll.succeed(resources)
        try await answer(fixture, try await nextLoad(fixture), with: overview())
        XCTAssertNil(minuteTimer(fixture))

        fixture.scheduler.poll?.fire()
        let unchanged = try await fixture.client.next()
        unchanged.succeed(resources)
        try await fixture.settled()
        XCTAssertFalse(fixture.client.hasPendingRequests, "An unchanged task list doesn't reload the overview.")
    }

    // MARK: - Reloads after writes

    @MainActor
    func testEachWorklogWriteReloadsTheShownOverview() async throws {
        let fixture = fixture()
        defer { fixture.cleanup() }
        try await showWindow(fixture)
        let writes: [(name: String, run: @MainActor () async throws -> Void)] = [
            (
                "deletion",
                {
                    fixture.worklogDeletion.open(worklog: oldWorklog)
                    try await self.chooseOverview(fixture)
                    fixture.worklogDeletion.submit()
                    let command = try await fixture.client.next()
                    XCTAssertEqual(command.operation, .delete(expected: oldWorklog))
                    command.deleted(worklog: oldWorklog)
                }
            ),
            (
                "correction",
                {
                    fixture.worklogCorrection.open(worklog: oldWorklog, timezone: TimeZone(identifier: "UTC")!)
                    try await self.chooseOverview(fixture)
                    fixture.worklogCorrection.setStart(parseTimestamp(oldWorklog.start)!.addingTimeInterval(600))
                    fixture.worklogCorrection.submit()
                    let command = try await fixture.client.next()
                    guard case .correct = command.operation else { return XCTFail("Expected a correction.") }
                    command.complete(.success(.corrected(WorklogCorrectionResult(worklog: oldWorklog))))
                }
            ),
            (
                "move",
                {
                    fixture.worklogMove.open(worklog: oldWorklog)
                    let candidates = try await fixture.client.next()
                    candidates.candidates([WorklogMoveCandidate(id: secondTask.id, name: secondTask.name)])
                    try await fixture.waitUntil("the move destination") { fixture.worklogMove.canSubmit }
                    try await self.chooseOverview(fixture)
                    fixture.worklogMove.submit()
                    let command = try await fixture.client.next()
                    XCTAssertEqual(command.operation, .move(expected: oldWorklog, destination: secondTask.id))
                    command.moved(worklog: oldWorklog)
                }
            ),
            (
                "split",
                {
                    fixture.worklogSplit.open(worklog: oldWorklog, timezone: TimeZone(identifier: "UTC")!)
                    try await self.chooseOverview(fixture)
                    fixture.worklogSplit.submit()
                    let command = try await fixture.client.next()
                    guard case .split = command.operation else { return XCTFail("Expected a split.") }
                    command.complete(.success(.divided(WorklogSplitResult(earlier: oldWorklog, later: oldWorklog))))
                }
            ),
        ]
        for write in writes {
            if fixture.features.navigation.shownTaskID == firstTask.id {
                fixture.features.worklogHistory.reload()
            } else {
                fixture.features.navigation.showTask(id: firstTask.id)
            }
            let history = try await fixture.client.next()
            XCTAssertEqual(history.operation, .history(task: firstTask.id, cursor: nil), write.name)
            history.succeed(HistoryPage(worklogs: [oldWorklog], nextCursor: nil, reset: false))
            try await fixture.settled()
            try await write.run()
            let refresh = try await fixture.client.next()
            XCTAssertEqual(refresh.operation, .refresh(fixture.features.connection.settings), write.name)
            refresh.succeed(resources)
            let load = try await nextLoad(fixture)
            try await answer(fixture, load, with: overview(worklogs: ["2025-01-01": [write.name]]))
            XCTAssertEqual(fixture.features.dayOverview.selectedDay?.segments.map(\.worklogId), [write.name])
        }
    }

    /// Selects the overview while a dialog is open and answers its load.
    @MainActor
    private func chooseOverview(_ fixture: Fixture) async throws {
        fixture.features.navigation.showDayOverview()
        try await answer(fixture, try await nextLoad(fixture), with: overview())
    }

    @MainActor
    func testATaskWriteReloadsTheShownOverviewForItsTaskNames() async throws {
        let fixture = fixture()
        defer { fixture.cleanup() }
        try await open(fixture)
        let reloading = Task { await fixture.sync.reloadAfterTaskWrite() }
        let refresh = try await fixture.client.next()
        refresh.succeed(resources)
        try await fixture.taskValue(reloading)
        try await answer(fixture, try await nextLoad(fixture), with: overview(worklogs: ["2025-01-01": ["w1"]]))
    }

    // MARK: - Superseded replies

    @MainActor
    func testAConnectionChangeWhileTheOverviewIsHiddenDropsItsStateAndItsOutstandingReply() async throws {
        let fixture = fixture()
        defer { fixture.cleanup() }
        try await showWindow(fixture)
        let overviewStore = fixture.features.dayOverview
        fixture.features.navigation.showDayOverview()
        let failed = try await nextLoad(fixture)
        try await fixture.update("the failure") {
            failed.fail(BridgeFailure(message: "Invalid time zone."))
        } until: {
            overviewStore.error != nil
        }
        overviewStore.reload()
        let old = try await nextLoad(fixture)
        XCTAssertTrue(overviewStore.isLoading)
        fixture.sync.setWindowVisible(false)

        let connecting = Task { await fixture.features.connection.connect(serverSettings) }
        let connect = try await fixture.client.next()
        connect.succeed(resources)
        _ = try await fixture.taskValue(connecting)
        XCTAssertNil(overviewStore.error, "The old connection's error goes with it.")
        XCTAssertFalse(overviewStore.isLoading, "The dropped reply can't end the loading.")
        old.succeed(overview(worklogs: ["2025-01-01": ["old"]]))
        try await fixture.settled()
        for _ in 0..<5 { await Task.yield() }
        XCTAssertTrue(overviewStore.days.isEmpty, "The old connection's reply is dropped.")
    }

    @MainActor
    func testAConnectionChangeWhileTheOverviewIsHiddenForgetsTheOldServersUpdateRequest() async throws {
        let fixture = fixture()
        defer { fixture.cleanup() }
        try await open(fixture)
        let overviewStore = fixture.features.dayOverview
        overviewStore.reload()
        let load = try await nextLoad(fixture)
        try await fixture.update("the update failure") {
            load.fail(BridgeFailure(message: "Update the server.", kind: BridgeFailure.serverUpdateRequired))
        } until: {
            overviewStore.needsServerUpdate
        }
        fixture.sync.setWindowVisible(false)

        let connecting = Task { await fixture.features.connection.connect(serverSettings) }
        let connect = try await fixture.client.next()
        connect.succeed(resources)
        _ = try await fixture.taskValue(connecting)
        XCTAssertFalse(overviewStore.needsServerUpdate)
    }

    @MainActor
    func testTheDurationsTickOnlyWhenAskedTo() async throws {
        let fixture = fixture()
        defer { fixture.cleanup() }
        try await fixture.start(TaskListResources(tasks: [firstTask, secondTask], active: activeWorklog))
        let tracking = fixture.features.tracking
        let elapsed = try XCTUnwrap(tracking.elapsedSeconds)
        let running = DayOverviewSegment(
            worklogId: activeWorklog.id, key: "\(activeWorklog.id)@2025-01-01", taskId: firstTask.id,
            taskName: firstTask.name, taskArchived: false, start: activeWorklog.start, end: activeWorklog.start,
            worklogStart: activeWorklog.start, worklogEnd: nil, startHour: 0, endHour: 0, seconds: elapsed + 100,
            offsetSeconds: 0, continuesBefore: false, continuesAfter: false, running: true)

        XCTAssertEqual(DayOverviewDurations(tracking: tracking, ticking: true).seconds(of: running), elapsed)
        XCTAssertEqual(DayOverviewDurations(tracking: tracking, ticking: false).seconds(of: running), elapsed + 100)
    }

    @MainActor
    func testAReplyThatANewerLoadSupersededIsDropped() async throws {
        let fixture = fixture()
        defer { fixture.cleanup() }
        try await open(fixture)
        let overviewStore = fixture.features.dayOverview

        overviewStore.selectPreviousDay()
        let older = try await nextLoad(fixture)
        overviewStore.selectPreviousDay()
        let newer = try await nextLoad(fixture)
        let current = overview(worklogs: ["2024-12-30": ["current"]])
        try await answer(fixture, newer, with: current)
        older.succeed(overview(worklogs: ["2024-12-30": ["superseded"]]))
        try await fixture.settled()
        for _ in 0..<5 { await Task.yield() }

        XCTAssertEqual(overviewStore.days, current.days)
        XCTAssertNil(overviewStore.error)
        XCTAssertEqual(overviewStore.selectedDay?.date, "2024-12-30")
    }

    @MainActor
    func testAConnectionChangeDropsTheOldReplyAndLoadsTheNewConnectionsToday() async throws {
        let fixture = fixture()
        defer { fixture.cleanup() }
        try await open(fixture)
        let overviewStore = fixture.features.dayOverview
        overviewStore.selectPreviousDay()
        let old = try await nextLoad(fixture)

        let connecting = Task { await fixture.features.connection.connect(serverSettings) }
        let connect = try await fixture.client.next()
        XCTAssertEqual(connect.operation, .connect(serverSettings))
        connect.succeed(resources)
        let connected = try await fixture.taskValue(connecting)
        XCTAssertTrue(connected)
        XCTAssertTrue(overviewStore.days.isEmpty)
        XCTAssertNil(overviewStore.selectedDay)
        XCTAssertTrue(overviewStore.isLoading)
        let fresh = try await nextLoad(fixture)
        old.succeed(overview(worklogs: ["2024-12-31": ["old"]]))
        for _ in 0..<5 { await Task.yield() }
        XCTAssertTrue(overviewStore.days.isEmpty, "The old connection's reply is dropped.")

        try await answer(fixture, fresh, with: overview(worklogs: ["2025-01-01": ["remote"]]))
        XCTAssertEqual(overviewStore.selectedDay?.date, "2025-01-01", "A new connection starts on today.")
        XCTAssertTrue(fixture.features.navigation.showsDayOverview)
    }

    // MARK: - Errors

    @MainActor
    func testAnOldServerShowsTheNeedsUpdateStateAndTheRestOfTheAppKeepsWorking() async throws {
        let fixture = fixture()
        defer { fixture.cleanup() }
        try await showWindow(fixture)
        let overviewStore = fixture.features.dayOverview
        fixture.features.navigation.showDayOverview()
        let load = try await nextLoad(fixture)
        try await fixture.update("the update failure") {
            load.fail(
                BridgeFailure(
                    message: "The tracker server doesn't support this command. Update the server.",
                    kind: BridgeFailure.serverUpdateRequired))
        } until: {
            overviewStore.needsServerUpdate
        }

        XCTAssertNil(overviewStore.error)
        XCTAssertFalse(overviewStore.isLoading)
        XCTAssertTrue(overviewStore.days.isEmpty)
        XCTAssertFalse(fixture.features.connection.stale)
        XCTAssertNil(fixture.features.connection.message)

        overviewStore.reload()
        let retry = try await nextLoad(fixture)
        XCTAssertFalse(overviewStore.isLoading, "The overview keeps asking for the update while it reloads.")
        XCTAssertTrue(overviewStore.needsServerUpdate)
        try await answer(fixture, retry, with: overview())
        XCTAssertFalse(overviewStore.needsServerUpdate)
    }

    @MainActor
    func testAnUnavailableTrackerKeepsTheDaysMarksTheConnectionAndReloadsOnceItRecovers() async throws {
        let fixture = fixture()
        defer { fixture.cleanup() }
        let days = overview(worklogs: ["2025-01-01": ["w1"]])
        try await open(fixture, reply: days)
        let overviewStore = fixture.features.dayOverview

        overviewStore.reload()
        let load = try await nextLoad(fixture)
        try await fixture.update("the failure") {
            load.fail(BridgeFailure(message: "The tracker is unavailable.", kind: "unavailable"))
        } until: {
            overviewStore.error != nil
        }
        XCTAssertEqual(overviewStore.error, "The tracker is unavailable.")
        XCTAssertEqual(overviewStore.days, days.days)
        XCTAssertFalse(overviewStore.needsServerUpdate)
        XCTAssertTrue(fixture.features.connection.stale)

        fixture.scheduler.poll?.fire()
        let poll = try await fixture.client.next()
        poll.succeed(resources)
        try await answer(fixture, try await nextLoad(fixture), with: overview())
        XCTAssertNil(overviewStore.error)
    }

    @MainActor
    func testRetryAfterAnUnavailableTrackerAsksForTheTaskListAndClearsTheBanner() async throws {
        let fixture = fixture()
        defer { fixture.cleanup() }
        try await open(fixture, reply: overview(worklogs: ["2025-01-01": ["w1"]]))
        let overviewStore = fixture.features.dayOverview
        overviewStore.reload()
        let load = try await nextLoad(fixture)
        try await fixture.update("the failure") {
            load.fail(BridgeFailure(message: "The tracker is unavailable.", kind: "unavailable"))
        } until: {
            overviewStore.error != nil
        }

        overviewStore.retry()
        let refresh = try await fixture.client.next()
        XCTAssertEqual(refresh.operation, .refresh(fixture.features.connection.settings))
        refresh.succeed(resources)
        try await answer(fixture, try await nextLoad(fixture), with: overview())
        XCTAssertNil(overviewStore.shownError, "The banner goes once the task list and the reloaded overview arrive.")

        overviewStore.retry()
        let reloaded = try await nextLoad(fixture)
        try await answer(fixture, reloaded, with: overview())
        XCTAssertNil(overviewStore.shownError, "A current connection reloads the overview.")
    }

    @MainActor
    func testAnOverviewWithoutAConnectionShowsWhyAndItsRetryAsksForTheTaskList() async throws {
        let fixture = Fixture(saved: serverSettings, calendar: berlin)
        defer { fixture.cleanup() }
        let overviewStore = fixture.features.dayOverview
        fixture.sync.start()
        let open = try await fixture.client.next()
        open.fail(BridgeFailure(message: "Server offline", kind: "unavailable"))
        try await fixture.settled()
        fixture.sync.setWindowVisible(true)
        let refresh = try await fixture.client.next()
        refresh.fail(BridgeFailure(message: "Server offline", kind: "unavailable"))
        try await fixture.settled()
        overviewStore.reload()
        try await fixture.settled()
        XCTAssertFalse(fixture.client.hasPendingRequests, "A hidden overview doesn't ask for the task list.")
        fixture.features.navigation.showDayOverview()
        try await fixture.settled()

        XCTAssertFalse(fixture.client.hasPendingRequests, "Nothing loads without a confirmed connection.")
        XCTAssertEqual(overviewStore.shownError, "Server offline")
        XCTAssertNil(overviewStore.selectedDay)

        overviewStore.retry()
        let retry = try await fixture.client.next()
        XCTAssertEqual(retry.operation, .refresh(serverSettings))
        retry.succeed(resources)
        try await answer(fixture, try await nextLoad(fixture), with: overview())
        XCTAssertNil(overviewStore.shownError)
        XCTAssertEqual(overviewStore.selectedDay?.date, "2025-01-01")
    }

    @MainActor
    func testAConnectionFailureThatEndsWhileTheOverviewIsHiddenLeavesNoError() async throws {
        let fixture = fixture()
        defer { fixture.cleanup() }
        try await showWindow(fixture)
        let overviewStore = fixture.features.dayOverview
        fixture.sync.setWindowVisible(false)
        fixture.scheduler.poll?.fire()
        let failed = try await fixture.client.next()
        failed.fail(BridgeFailure(message: "Server offline", kind: "unavailable"))
        try await fixture.settled()
        XCTAssertEqual(overviewStore.shownError, "Server offline")

        fixture.scheduler.poll?.fire()
        let recovered = try await fixture.client.next()
        recovered.succeed(resources)
        try await fixture.settled()
        XCTAssertNil(overviewStore.shownError, "The overview opens without the failure that already ended.")
        XCTAssertFalse(fixture.client.hasPendingRequests)
    }

    @MainActor
    func testAFailedLoadThatEndsWhileTheOverviewIsHiddenLeavesNoError() async throws {
        let fixture = fixture()
        defer { fixture.cleanup() }
        try await open(fixture, reply: overview(worklogs: ["2025-01-01": ["w1"]]))
        let overviewStore = fixture.features.dayOverview

        overviewStore.reload()
        let load = try await nextLoad(fixture)
        try await fixture.update("the failure") {
            load.fail(BridgeFailure(message: "Server offline", kind: "unavailable"))
        } until: {
            overviewStore.error != nil
        }
        fixture.sync.setWindowVisible(false)
        fixture.scheduler.poll?.fire()
        let recovered = try await fixture.client.next()
        recovered.succeed(resources)
        try await fixture.settled()

        XCTAssertNil(overviewStore.error, "The hidden overview drops its failed load once the connection recovers.")
        XCTAssertFalse(fixture.client.hasPendingRequests, "A hidden overview doesn't load.")
    }

    @MainActor
    func testAHiddenOverviewKeepsItsFailedLoadWhileTheConnectionStaysCurrent() async throws {
        let fixture = fixture()
        defer { fixture.cleanup() }
        try await open(fixture, reply: overview(worklogs: ["2025-01-01": ["w1"]]))
        let overviewStore = fixture.features.dayOverview

        overviewStore.reload()
        let load = try await nextLoad(fixture)
        try await fixture.update("the failure") {
            load.fail(BridgeFailure(message: "Invalid time zone."))
        } until: {
            overviewStore.error != nil
        }
        fixture.sync.setWindowVisible(false)
        fixture.scheduler.poll?.fire()
        let poll = try await fixture.client.next()
        poll.succeed(resources)
        try await fixture.settled()

        XCTAssertFalse(fixture.features.connection.stale)
        XCTAssertEqual(overviewStore.error, "Invalid time zone.", "Only the end of an outage drops a hidden error.")
    }

    @MainActor
    func testAFailedPollShowsTheConnectionFailureAndTheRecoveryReloadsTheShownOverview() async throws {
        let fixture = fixture()
        defer { fixture.cleanup() }
        let days = overview(worklogs: ["2025-01-01": ["w1"]])
        try await open(fixture, reply: days)
        let overviewStore = fixture.features.dayOverview

        fixture.scheduler.poll?.fire()
        let failed = try await fixture.client.next()
        failed.fail(BridgeFailure(message: "Server offline", kind: "unavailable"))
        try await fixture.settled()
        XCTAssertNil(overviewStore.error, "The overview's own load didn't fail.")
        XCTAssertEqual(overviewStore.shownError, "Server offline")
        XCTAssertEqual(overviewStore.days, days.days)

        fixture.scheduler.poll?.fire()
        let recovered = try await fixture.client.next()
        recovered.succeed(resources)
        try await answer(fixture, try await nextLoad(fixture), with: overview())
        XCTAssertNil(overviewStore.shownError)
        XCTAssertEqual(overviewStore.days, overview().days, "The overview reloads after the outage.")
    }

    @MainActor
    func testAGeneralFailureKeepsTheConnectionAndAnUnchangedTaskListDoesNotRetry() async throws {
        let fixture = fixture()
        defer { fixture.cleanup() }
        try await open(fixture)
        let overviewStore = fixture.features.dayOverview

        overviewStore.reload()
        let load = try await nextLoad(fixture)
        try await fixture.update("the failure") {
            load.fail(BridgeFailure(message: "Invalid time zone."))
        } until: {
            overviewStore.error != nil
        }
        XCTAssertFalse(fixture.features.connection.stale)
        fixture.scheduler.poll?.fire()
        let poll = try await fixture.client.next()
        poll.succeed(resources)
        try await fixture.settled()
        XCTAssertFalse(fixture.client.hasPendingRequests)
        XCTAssertEqual(overviewStore.error, "Invalid time zone.")
    }

    // MARK: - Selection

    @MainActor
    func testTheOverviewSelectionSurvivesReopeningTheWindowReloadsTabsAndConnectionChanges() async throws {
        let fixture = fixture()
        defer { fixture.cleanup() }
        try await open(fixture)
        let catalog = fixture.features.taskCatalog
        let navigation = fixture.features.navigation
        XCTAssertTrue(navigation.showsDayOverview)
        XCTAssertNil(navigation.shownTaskID)
        XCTAssertNil(navigation.shownTask)

        fixture.sync.setWindowVisible(false)
        fixture.sync.setWindowVisible(true)
        try await answer(fixture, try await loadAndRefresh(fixture), with: overview())
        XCTAssertTrue(navigation.showsDayOverview, "The reopened window restores the overview.")

        catalog.changeTab(.archived)
        catalog.changeTab(.active)
        XCTAssertTrue(navigation.showsDayOverview)

        let connecting = Task { await fixture.features.connection.connect(serverSettings) }
        let connect = try await fixture.client.next()
        connect.succeed(resources)
        _ = try await fixture.taskValue(connecting)
        try await answer(fixture, try await nextLoad(fixture), with: overview())
        XCTAssertTrue(navigation.showsDayOverview)
        XCTAssertNil(navigation.shownTaskID)

        navigation.showTask(id: secondTask.id)
        XCTAssertFalse(navigation.showsDayOverview)
        XCTAssertEqual(navigation.shownTaskID, secondTask.id)
        let history = try await fixture.client.next()
        XCTAssertEqual(history.operation, .history(task: secondTask.id, cursor: nil))
        history.succeed(emptyPage)
        try await fixture.settled()
    }
}
