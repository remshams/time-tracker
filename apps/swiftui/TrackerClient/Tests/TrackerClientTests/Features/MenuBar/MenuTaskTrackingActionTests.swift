import XCTest
@testable import TrackerClient

final class MenuTaskTrackingActionTests: XCTestCase {
    @MainActor
    func testIdleTaskStartsAndRunningTaskStopsItsCapturedWorklog() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        try await fixture.start(TaskListResources(tasks: [firstTask, secondTask], active: activeWorklog))
        let content = TrackerMenuContent(fixture.features.menuSources.read())
        let running = try XCTUnwrap((content.todayTasks + content.otherTasks).first { $0.id == firstTask.id })
        let idle = try XCTUnwrap(content.otherTasks.first { $0.id == secondTask.id })
        XCTAssertEqual(running.trackingAction(in: content), .stop(activeWorklog.id))
        XCTAssertEqual(idle.trackingAction(in: content), .start(secondTask.id))
    }

    @MainActor
    func testBusyRunningTaskCannotFallBackToStarting() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        try await fixture.start(TaskListResources(tasks: [firstTask, secondTask], active: activeWorklog))
        fixture.features.tracking.startTracking(taskID: secondTask.id)
        let content = TrackerMenuContent(fixture.features.menuSources.read())
        XCTAssertFalse(content.canStopTracking)
        let running = TrackerMenuTask(
            task: firstTask, projectName: nil, durationText: DurationLineText(placeholder: "-"), isRunning: true,
            canStart: true)
        XCTAssertNil(running.trackingAction(in: content))
        let idle = try XCTUnwrap(content.otherTasks.first { $0.id == secondTask.id })
        XCTAssertFalse(idle.canStart)
        XCTAssertNil(idle.trackingAction(in: content))
    }

    @MainActor
    func testRunningTaskWithoutAnActiveWorklogCannotFallBackToStarting() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        try await fixture.start(TaskListResources(tasks: [firstTask], active: nil))
        let content = TrackerMenuContent(fixture.features.menuSources.read())
        XCTAssertNil(content.activeWorklogID)
        let running = TrackerMenuTask(
            task: firstTask, projectName: nil, durationText: DurationLineText(placeholder: "-"), isRunning: true,
            canStart: true)
        XCTAssertNil(running.trackingAction(in: content))
    }

    @MainActor
    func testStaleMenuCannotStartOrStopTracking() async throws {
        let fixture = Fixture(saved: serverSettings)
        defer { fixture.cleanup() }
        try await fixture.start(TaskListResources(tasks: [firstTask, secondTask], active: activeWorklog))
        fixture.scheduler.poll?.fire()
        let poll = try await fixture.client.next()
        poll.fail(BridgeFailure(message: "Server unavailable", kind: "unavailable"))
        try await fixture.settled()
        let content = TrackerMenuContent(fixture.features.menuSources.read())
        XCTAssertTrue(content.isStale)
        let running = TrackerMenuTask(
            task: firstTask, projectName: nil, durationText: DurationLineText(placeholder: "-"), isRunning: true,
            canStart: true)
        let idle = TrackerMenuTask(
            task: secondTask, projectName: nil, durationText: DurationLineText(placeholder: "-"), isRunning: false,
            canStart: true)
        XCTAssertNil(running.trackingAction(in: content))
        XCTAssertNil(idle.trackingAction(in: content))
    }

    @MainActor
    func testArchivedTaskRemainsCopyableAndCannotStartEvenWithAnOutdatedCapability() async throws {
        let fixture = Fixture(reports: true)
        defer { fixture.cleanup() }
        try await fixture.start(
            TaskListResources(tasks: [archivedTask], active: nil),
            rows: [TaskReportTotal(taskId: archivedTask.id, durationMicroseconds: 60_000_000)])
        let content = TrackerMenuContent(fixture.features.menuSources.read())
        let entry = try XCTUnwrap(content.todayTasks.first)
        XCTAssertNil(entry.trackingAction(in: content))
        let outdated = TrackerMenuTask(
            task: archivedTask, projectName: nil, durationText: entry.durationText,
            isRunning: false, canStart: true)
        XCTAssertNil(outdated.trackingAction(in: content))
        XCTAssertEqual(
            fixture.features.menuBar.menuCopyValue(.copyName, taskID: archivedTask.id, connection: .local),
            archivedTask.name)
        XCTAssertEqual(
            fixture.features.menuBar.menuCopyValue(.copyExact, taskID: archivedTask.id, connection: .local), "1m 0s")
        XCTAssertNil(fixture.features.tracking.active)
    }

    @MainActor
    func testFrozenStopActionKeepsItsWorklogIdentityAndTheActionRejectsAChangedWorklog() async throws {
        let fixture = Fixture(saved: serverSettings)
        defer { fixture.cleanup() }
        try await fixture.start(TaskListResources(tasks: [firstTask], active: activeWorklog))
        let menu = MenuHarness(fixture, showDailyTotal: true)
        let observer = menu.observer
        observer.menuOpened()
        let captured = observer.content
        let entry = try XCTUnwrap((captured.todayTasks + captured.otherTasks).first)
        let changed = WorklogItem(
            id: "worklog-from-other-client", taskId: firstTask.id,
            start: activeWorklog.start, end: nil)
        fixture.scheduler.poll?.fire()
        let poll = try await fixture.client.next()
        poll.succeed(TaskListResources(tasks: [firstTask], active: changed))
        let history = try await fixture.client.next()
        history.succeed(emptyPage)
        try await fixture.settled()
        try await menu.settled()
        XCTAssertEqual(entry.trackingAction(in: observer.content), .stop(activeWorklog.id))
        guard case .stop(let id) = try XCTUnwrap(entry.trackingAction(in: captured)) else {
            return XCTFail("Expected the captured stop action")
        }
        let count = fixture.client.operations.count
        fixture.features.tracking.stopTracking(worklogID: id)
        XCTAssertEqual(fixture.client.operations.count, count)
        XCTAssertEqual(fixture.features.tracking.active?.id, changed.id)
        observer.menuClosed()
        XCTAssertEqual(entry.trackingAction(in: observer.content), .stop(changed.id))
    }
}
