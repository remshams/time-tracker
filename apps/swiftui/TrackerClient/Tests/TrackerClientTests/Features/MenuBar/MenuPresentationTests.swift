import XCTest
@testable import TrackerClient

final class MenuPresentationTests: XCTestCase {
    @MainActor
    func testRunningTaskNameFollowsConnectionTrackingAndCatalog() async throws {
        let unconfirmed = Fixture()
        defer { unconfirmed.cleanup() }
        XCTAssertEqual(unconfirmed.features.menuSources.read().runningTaskName, "Waiting for tracker state")

        let orphan = WorklogItem(id: "worklog-orphan", taskId: "missing-task", start: activeWorklog.start, end: nil)
        let cases = [
            (TaskListResources(tasks: [firstTask], active: nil), "No timer running"),
            (TaskListResources(tasks: [firstTask], active: activeWorklog), firstTask.name),
            (TaskListResources(tasks: [firstTask], active: orphan), "Unknown task"),
        ]
        for (resources, expected) in cases {
            let fixture = Fixture()
            defer { fixture.cleanup() }
            try await fixture.start(resources)
            XCTAssertEqual(fixture.features.menuSources.read().runningTaskName, expected)
        }
    }

    @MainActor
    func testMenuRebuildsWhenTheRunningTaskNameChanges() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        let menu = MenuHarness(fixture, showDailyTotal: false)
        try await fixture.start(TaskListResources(tasks: [firstTask], active: activeWorklog))
        try await menu.settled()
        XCTAssertEqual(menu.observer.content.runningTaskName, firstTask.name)
    }

    @MainActor
    func testOpenSubmenuKeepsNavigationStableWhileValuesAdvanceAcrossTicksAndPolls() async throws {
        let fixture = Fixture(saved: serverSettings, reports: true)
        defer { fixture.cleanup() }
        fixture.sync.setWindowVisible(true)
        let resources = TaskListResources(tasks: [firstTask, secondTask], active: activeWorklog)
        let rows = [TaskReportTotal(taskId: firstTask.id, durationMicroseconds: 10_000_000)]
        try await fixture.start(resources, rows: rows)
        let menu = MenuHarness(fixture, showDailyTotal: true)
        let observer = menu.observer
        var labelChanges = 0
        var valueChanges = 0
        observer.onLabelChange = { labelChanges += 1 }
        observer.onValuesChange = { valueChanges += 1 }
        let windowTimer = ObservationProbe { ViewReads.timer(fixture.features) }
        let windowControls = ObservationProbe { ViewReads.controls(fixture.features) }
        observer.menuOpened()
        let originalContent = observer.content
        let originalLabel = observer.label
        let display = try XCTUnwrap(fixture.scheduler.display)
        for step in 1...3 {
            fixture.advanceClock(by: 60)
            display.fire()
            XCTAssertTrue(windowTimer.consume(), "Freezing a menu must not freeze the window's clock.")
            try await menu.settled()
            let totals = fixture.features.dailyTotals
            XCTAssertEqual(
                observer.values.elapsedText,
                fixture.features.tracking.elapsedSeconds.map { DurationLineText(seconds: $0) })
            XCTAssertEqual(
                observer.values.totalText, totals.dayTotal.map { DurationLineText(seconds: wholeSeconds($0)) })
            XCTAssertEqual(
                observer.values.taskDurationTexts[firstTask.id],
                totals.taskDurations[firstTask.id].map { DurationLineText(seconds: wholeSeconds($0)) })
            fixture.scheduler.poll?.fire()
            let poll = try await fixture.client.next()
            XCTAssertEqual(observer.content, originalContent)
            let updatedRows = [
                TaskReportTotal(
                    taskId: firstTask.id,
                    durationMicroseconds: Int64(10 + step * 60) * 1_000_000)
            ]
            poll.succeed(TaskListTotalsRefresh(taskList: resources, rows: updatedRows))
            try await fixture.settledAfterHistoryReload()
            try await menu.settled()
        }
        XCTAssertEqual(observer.content, originalContent)
        XCTAssertEqual(labelChanges, 0)
        XCTAssertGreaterThanOrEqual(valueChanges, 3)
        XCTAssertFalse(windowControls.consume(), "Background polls must keep the window's controls stable.")
        XCTAssertEqual(observer.label, originalLabel)
        observer.menuClosed()
        XCTAssertNotEqual(observer.content, originalContent)
        XCTAssertEqual(labelChanges, 1)
        XCTAssertEqual(
            observer.content.elapsedText, fixture.features.tracking.elapsedSeconds.map { DurationLineText(seconds: $0) }
        )
        XCTAssertTrue(observer.content.canStopTracking)
    }

    @MainActor
    func testClosedMenuKeepsObservingEveryStoreAfterChangesWhileOpen() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        try await fixture.start(TaskListResources(tasks: [firstTask, secondTask], active: activeWorklog))
        let menu = MenuHarness(fixture, showDailyTotal: false)
        let observer = menu.observer
        var labelChanges = 0
        observer.onLabelChange = { labelChanges += 1 }
        observer.menuOpened()
        fixture.scheduler.poll?.fire()
        let stop = try await fixture.client.next()
        stop.succeed(TaskListResources(tasks: [firstTask, secondTask], active: nil))
        let history = try await fixture.client.next()
        history.succeed(emptyPage)
        try await fixture.settled()
        try await menu.settled()
        XCTAssertEqual(observer.label.status, "Tracking: First task")
        XCTAssertEqual(labelChanges, 0)
        observer.menuClosed()
        XCTAssertEqual(observer.label.status, "Stopped. Last tracked: First task")
        XCTAssertEqual(labelChanges, 1)
        let replacement = WorklogItem(id: "replacement", taskId: secondTask.id, start: activeWorklog.start, end: nil)
        fixture.scheduler.poll?.fire()
        let start = try await fixture.client.next()
        start.succeed(TaskListResources(tasks: [firstTask, secondTask], active: replacement))
        try await fixture.settled()
        try await menu.settled()
        XCTAssertEqual(observer.label.status, "Tracking: Second task")
        XCTAssertEqual(labelChanges, 2)
    }

    @MainActor
    func testLabelPublishesOnlyMinuteChangesAndHonorsHiddenTotal() async throws {
        let fixture = Fixture(reports: true)
        defer { fixture.cleanup() }
        try await fixture.start(
            TaskListResources(tasks: [firstTask], active: activeWorklog),
            rows: [TaskReportTotal(taskId: firstTask.id, durationMicroseconds: 10_000_000)])
        fixture.features.menuBar.setClockEnabled(true)
        let menu = MenuHarness(fixture, showDailyTotal: true)
        let observer = menu.observer
        var changes = 0
        observer.onLabelChange = { changes += 1 }
        XCTAssertTrue(observer.label.indicator.isRunning)
        XCTAssertEqual(observer.label.status, "Tracking: First task")
        XCTAssertEqual(observer.label.totalText, "0:00")
        XCTAssertEqual(
            observer.label.help,
            "Tracking: First task\nTotal today: 0:00\nTime logged today in your local time zone")
        XCTAssertEqual(observer.label.spokenTotal, "0 minutes")
        try await menu.tick(1)
        XCTAssertEqual(changes, 0, "Seconds in accessibility or help text must not invalidate the status label.")
        try await menu.tick(49)
        XCTAssertEqual(observer.label.totalText, "0:01")
        XCTAssertEqual(observer.label.spokenTotal, "1 minute")
        XCTAssertEqual(changes, 1)
        observer.setShowDailyTotal(false)
        XCTAssertNil(observer.label.totalText)
        XCTAssertNil(observer.label.spokenTotal)
        XCTAssertEqual(observer.label.help, observer.label.status)
        XCTAssertEqual(changes, 2)
        try await menu.tick(3_600)
        XCTAssertEqual(changes, 2)
        observer.setShowDailyTotal(true)
        XCTAssertEqual(observer.label.totalText, "1:01")
        XCTAssertEqual(observer.label.spokenTotal, "1 hour, 1 minute")
        XCTAssertEqual(changes, 3)
    }

    @MainActor
    func testOpeningCapturesFreshTimeAndUpdatesKeepTheSnapshotUntilClose() async throws {
        let fixture = Fixture(reports: true)
        defer { fixture.cleanup() }
        try await fixture.start(
            TaskListResources(tasks: [firstTask], active: activeWorklog),
            rows: [TaskReportTotal(taskId: firstTask.id, durationMicroseconds: 5_000_000)])
        let menu = MenuHarness(fixture, showDailyTotal: true)
        let observer = menu.observer
        fixture.advanceClock(by: 60)
        menu.menuOpened()
        XCTAssertEqual(observer.content.totalText.text, "0:01:05")
        XCTAssertEqual(observer.label.totalText, "0:01")
        fixture.advanceClock(by: 60)
        observer.setShowDailyTotal(false)
        XCTAssertEqual(observer.content.totalText.text, "0:01:05")
        XCTAssertEqual(observer.label.totalText, "0:01")
        menu.menuClosed()
        XCTAssertEqual(observer.content.totalText.text, "0:02:05")
        XCTAssertNil(observer.label.totalText)
        observer.setShowDailyTotal(true)
        XCTAssertEqual(observer.label.totalText, "0:02")
        XCTAssertEqual(observer.content.totalText.text, "0:02:05")
    }

    @MainActor
    func testMenuEntriesUseDailyTotalsAndSortTasksWithoutTimeByNameThenID() async throws {
        let fixture = Fixture(reports: true)
        defer { fixture.cleanup() }
        let twin = TaskItem(id: "task-three", name: secondTask.name, archived: false, latestStart: nil)
        let another = TaskItem(id: "task-zulu", name: "Another task", archived: false, latestStart: nil)
        let emptyArchive = TaskItem(id: "archive-empty", name: "Empty archived task", archived: true, latestStart: nil)
        let rows = [
            TaskReportTotal(taskId: archivedTask.id, durationMicroseconds: 30_000_000),
            TaskReportTotal(taskId: firstTask.id, durationMicroseconds: 10_000_000),
        ]
        try await fixture.start(
            TaskListResources(
                tasks: [secondTask, twin, archivedTask, emptyArchive, firstTask, another],
                active: activeWorklog), rows: rows)
        let observer = MenuHarness(fixture, showDailyTotal: true).observer
        XCTAssertEqual(observer.content.todayTasks.map(\.id), [archivedTask.id, firstTask.id])
        XCTAssertEqual(observer.content.todayTasks.map(\.durationText.text), ["0:00:30", "0:00:10"])
        XCTAssertEqual(observer.content.todayTasks.map(\.isRunning), [false, true])
        XCTAssertEqual(observer.content.todayTasks.map(\.canStart), [false, false])
        XCTAssertEqual(observer.content.otherTasks.map(\.id), [another.id, twin.id, secondTask.id])
        XCTAssertTrue(observer.content.otherTasks.allSatisfy(\.canStart))
        XCTAssertEqual(observer.content.totalText.text, "0:00:40")
        XCTAssertEqual(observer.content.activeWorklogID, activeWorklog.id)
        XCTAssertTrue(observer.content.canStopTracking)
    }

    @MainActor
    func testFrozenMenuTargetsAreRevalidatedAgainstChangedServerState() async throws {
        let fixture = Fixture(saved: serverSettings)
        defer { fixture.cleanup() }
        try await fixture.start(TaskListResources(tasks: [firstTask, secondTask], active: activeWorklog))
        let menu = MenuHarness(fixture, showDailyTotal: true)
        let observer = menu.observer
        observer.menuOpened()
        let target = try XCTUnwrap(observer.content.otherTasks.first { $0.id == secondTask.id })
        XCTAssertTrue(target.canStart)
        let changed = WorklogItem(
            id: "worklog-from-other-client", taskId: firstTask.id,
            start: activeWorklog.start, end: nil)
        let archived = TaskItem(id: secondTask.id, name: secondTask.name, archived: true, latestStart: nil)
        fixture.scheduler.poll?.fire()
        let poll = try await fixture.client.next()
        poll.succeed(TaskListResources(tasks: [firstTask, archived], active: changed))
        let history = try await fixture.client.next()
        history.succeed(emptyPage)
        try await fixture.settled()
        try await menu.settled()
        let count = fixture.client.operations.count
        fixture.features.tracking.stopTracking(worklogID: try XCTUnwrap(observer.content.activeWorklogID))
        fixture.features.tracking.startTracking(taskID: target.id)
        XCTAssertEqual(fixture.client.operations.count, count)
        XCTAssertEqual(fixture.features.tracking.active?.id, changed.id)
        XCTAssertEqual(observer.content.activeWorklogID, activeWorklog.id)
        observer.menuClosed()
        XCTAssertEqual(observer.content.activeWorklogID, changed.id)
        XCTAssertFalse(observer.content.otherTasks.contains { $0.id == secondTask.id })
    }

    @MainActor
    func testIdleAndUnavailableLabelsAndUnchangedContentDoNotNotify() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        let menu = MenuHarness(fixture, showDailyTotal: true)
        let observer = menu.observer
        XCTAssertFalse(observer.label.indicator.isRunning)
        XCTAssertEqual(observer.label.status, "Tracking status unavailable")
        XCTAssertEqual(observer.label.totalText, "-")
        XCTAssertEqual(observer.label.spokenTotal, "-")
        XCTAssertEqual(observer.content.totalText.text, "Unavailable")
        XCTAssertEqual(observer.content.totalsExplanation, "Today's total is unavailable")
        XCTAssertNil(observer.content.activeWorklogID)
        XCTAssertNil(observer.content.elapsedText)
        XCTAssertTrue(observer.content.todayTasks.isEmpty)
        try await fixture.start(TaskListResources(tasks: [firstTask], active: nil))
        try await menu.settled()
        XCTAssertFalse(observer.label.indicator.isRunning)
        XCTAssertEqual(observer.label.status, "No task tracked yet")
        XCTAssertEqual(observer.content.otherTasks.first?.durationText.text, "-")
        let content = observer.content
        var labelChanges = 0
        var valueChanges = 0
        observer.onLabelChange = { labelChanges += 1 }
        observer.onValuesChange = { valueChanges += 1 }
        observer.setShowDailyTotal(true)
        XCTAssertEqual(observer.content, content)
        XCTAssertEqual(labelChanges, 0)
        XCTAssertEqual(valueChanges, 0)
    }

    @MainActor
    func testOutageNamesTheLastConfirmedStateOnlyOnceThereIsOne() async throws {
        let repository = MemoryLastTrackedTasks()
        repository.save(taskID: firstTask.id, for: serverSettings)
        let fixture = Fixture(saved: serverSettings, lastTrackedTasks: repository)
        defer { fixture.cleanup() }
        fixture.sync.start()
        let open = try await fixture.client.next()
        open.fail(BridgeFailure(message: "Server unavailable", kind: "unavailable"))
        try await fixture.settled()
        let unconfirmed = fixture.features.menuSources.read()
        XCTAssertTrue(TrackerMenuContent(unconfirmed).isStale)
        XCTAssertFalse(TrackerMenuContent(unconfirmed).showsLastConfirmedState)
        XCTAssertEqual(
            TrackerMenuLabelContent(unconfirmed, showDailyTotal: false).status, "Tracking status unavailable",
            "The task remembered from an earlier start of the app has no name before the first answer.")

        fixture.scheduler.poll?.fire()
        try await fixture.client.next().succeed(emptyTaskListResources)
        try await fixture.settled()
        XCTAssertFalse(TrackerMenuContent(fixture.features.menuSources.read()).showsLastConfirmedState)

        fixture.scheduler.poll?.fire()
        try await fixture.client.next().fail(BridgeFailure(message: "Server unavailable", kind: "unavailable"))
        try await fixture.settled()
        let confirmed = fixture.features.menuSources.read()
        XCTAssertTrue(TrackerMenuContent(confirmed).showsLastConfirmedState)
        XCTAssertEqual(
            TrackerMenuLabelContent(confirmed, showDailyTotal: false).status,
            "Tracking status unavailable. Last confirmed task: Unavailable task")
    }

    @MainActor
    func testLoadingAndFailedReportsShareTheirExplanationWithTheMenu() async throws {
        let fixture = Fixture(reports: true)
        defer { fixture.cleanup() }
        fixture.sync.start()
        let open = try await fixture.client.next()
        open.succeed(emptyTaskListResources)
        let report = try await fixture.client.next()
        let menu = MenuHarness(fixture, showDailyTotal: true)
        let observer = menu.observer
        XCTAssertEqual(observer.content.dailyTotalsStatus, .loading)
        XCTAssertEqual(observer.content.totalsExplanation, "Loading today's totals")
        report.fail(BridgeFailure(message: "Today's report failed"))
        try await fixture.settled()
        try await menu.settled()
        XCTAssertEqual(observer.content.dailyTotalsStatus, .unavailable)
        XCTAssertEqual(observer.content.totalsExplanation, "Today's report failed")
        XCTAssertEqual(observer.label.totalText, "-")
        XCTAssertEqual(observer.label.spokenTotal, "-")
    }

    @MainActor
    func testReportFailureShowsCachedTotalAndStaleTrackingLabel() async throws {
        let fixture = Fixture(saved: serverSettings, reports: true)
        defer { fixture.cleanup() }
        try await fixture.start(
            TaskListResources(tasks: [firstTask], active: activeWorklog),
            rows: [TaskReportTotal(taskId: firstTask.id, durationMicroseconds: 90_000_000)])
        let menu = MenuHarness(fixture, showDailyTotal: true)
        let observer = menu.observer
        fixture.scheduler.poll?.fire()
        let poll = try await fixture.client.next()
        poll.fail(BridgeFailure(message: "Server unavailable", kind: "unavailable"))
        try await fixture.settled()
        try await menu.settled()
        XCTAssertTrue(observer.content.isStale)
        XCTAssertFalse(observer.label.indicator.isRunning)
        XCTAssertEqual(observer.label.status, "Tracking status unavailable. Last confirmed task: First task")
        XCTAssertEqual(observer.label.totalText, "~0:01")
        XCTAssertEqual(observer.label.spokenTotal, "about 1 minute")
        XCTAssertEqual(observer.content.dailyTotalsStatus, .cached)
        XCTAssertEqual(observer.content.totalText.text, "~0:01:30")
        XCTAssertEqual(
            observer.content.totalsExplanation,
            "Today's total uses cached tracker state. Running time may be unconfirmed.")
        XCTAssertFalse(observer.content.canStopTracking)
    }
}
