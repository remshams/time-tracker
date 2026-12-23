import XCTest
@testable import TrackerClient

final class RefreshPresentationTests: XCTestCase {
    @MainActor
    func testSelectedResourcesPublishTogetherAndPreserveLoadedIdleState() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        XCTAssertTrue(fixture.features.taskCatalog.tasks.isEmpty)
        XCTAssertEqual(fixture.features.menuSources.read().runningTaskName, "Waiting for tracker state")
        try await fixture.start(TaskListResources(tasks: [firstTask], active: nil))
        XCTAssertEqual(fixture.features.taskCatalog.tasks, [firstTask])
        XCTAssertNil(fixture.features.tracking.active)
        XCTAssertEqual(fixture.features.menuSources.read().runningTaskName, "No timer running")
        fixture.sync.refresh()
        let refresh = try await fixture.client.next()
        let running = WorklogItem(id: "worklog-second", taskId: secondTask.id, start: activeWorklog.start, end: nil)
        let next = TaskListResources(tasks: [firstTask, secondTask], active: running)
        XCTAssertEqual(
            fixture.features.taskCatalog.tasks, [firstTask], "The waiting refresh must keep the shown tasks.")
        XCTAssertNil(fixture.features.tracking.active)
        refresh.succeed(next)
        try await fixture.settled()
        XCTAssertEqual(fixture.features.taskCatalog.tasks, next.catalog.value)
        XCTAssertEqual(fixture.features.tracking.active, running)
    }

    @MainActor
    func testUnchangedPollNotifiesNoConnectionHistoryOrTrackingReader() async throws {
        let fixture = Fixture(saved: serverSettings)
        defer { fixture.cleanup() }
        let resources = TaskListResources(tasks: [firstTask], active: activeWorklog)
        try await fixture.start(resources)
        let connection = ConnectionProbes(fixture.features.connection)
        let history = HistoryProbes(fixture.features.worklogHistory)
        let tracking = TrackingProbes(fixture.features.tracking)

        fixture.scheduler.poll?.fire()
        try await fixture.client.next().succeed(resources)
        try await fixture.settled()
        XCTAssertEqual(connection.changed(), [])
        XCTAssertEqual(history.changed(), [])
        XCTAssertEqual(tracking.changed(), [])
    }

    @MainActor
    func testRunningTotalTicksInvalidateOnlyRunningTaskRow() async throws {
        let fixture = Fixture(saved: serverSettings, reports: true)
        defer { fixture.cleanup() }
        fixture.sync.setWindowVisible(true)
        try await fixture.start(
            TaskListResources(tasks: [firstTask, secondTask], active: activeWorklog),
            rows: [
                TaskReportTotal(taskId: firstTask.id, durationMicroseconds: 10_000_000),
                TaskReportTotal(taskId: secondTask.id, durationMicroseconds: 20_000_000),
            ])
        let totals = TaskTotalProbes(fixture.features.dailyTotals, taskIDs: [firstTask.id, secondTask.id])
        let content = ObservationProbe { ViewReads.content(fixture.features) }
        let count = fixture.client.operations.count
        var redraws: [Set<String>] = []
        let display = try XCTUnwrap(fixture.scheduler.display)
        for _ in 0..<3 {
            fixture.advanceClock(by: 1)
            display.fire()
            redraws.append(totals.changed())
            assertRefreshed(fixture)
        }
        XCTAssertEqual(
            redraws, Array(repeating: Set([firstTask.id]), count: 3),
            "A running duration must leave completed task rows unchanged.")
        XCTAssertFalse(content.consume())
        XCTAssertEqual(fixture.client.operations.count, count)
        display.fire()
        XCTAssertEqual(totals.changed(), [])
    }

    @MainActor
    func testServerPollUpdatesOnlyChangedTotalWithoutInvalidatingLists() async throws {
        let fixture = Fixture(saved: serverSettings, reports: true)
        defer { fixture.cleanup() }
        let resources = TaskListResources(tasks: [firstTask, secondTask], active: activeWorklog)
        try await fixture.start(
            resources,
            rows: [
                TaskReportTotal(taskId: firstTask.id, durationMicroseconds: 10_000_000),
                TaskReportTotal(taskId: secondTask.id, durationMicroseconds: 20_000_000),
            ])
        let totals = TaskTotalProbes(fixture.features.dailyTotals, taskIDs: [firstTask.id, secondTask.id])
        let lists = ObservationProbe { ViewReads.content(fixture.features) }
        fixture.scheduler.poll?.fire()
        let poll = try await fixture.client.next()
        poll.succeed(
            TaskListTotalsRefresh(
                taskList: resources,
                rows: [
                    TaskReportTotal(taskId: firstTask.id, durationMicroseconds: 10_000_000),
                    TaskReportTotal(taskId: secondTask.id, durationMicroseconds: 25_000_000),
                ]))
        try await fixture.settled()
        assertRefreshed(fixture)
        XCTAssertEqual(totals.changed(), Set([secondTask.id]))
        XCTAssertFalse(lists.consume())
        XCTAssertEqual(fixture.features.dailyTotals.taskTotal(taskID: firstTask.id).content?.seconds, 10)
        XCTAssertEqual(fixture.features.dailyTotals.taskTotal(taskID: secondTask.id).content?.seconds, 25)
        // Closing the menu that isn't open changes nothing.
        fixture.sync.setMenuVisible(false)
        XCTAssertEqual(totals.changed(), [], "An unchanged report must not redraw the rows again.")
    }

    @MainActor
    func testPollKeepsCompletedRowStableWhileRunningProjectionAdvances() async throws {
        let fixture = Fixture(saved: serverSettings, reports: true)
        defer { fixture.cleanup() }
        let resources = TaskListResources(tasks: [firstTask, secondTask], active: activeWorklog)
        try await fixture.start(
            resources,
            rows: [
                TaskReportTotal(taskId: firstTask.id, durationMicroseconds: 10_000_000),
                TaskReportTotal(taskId: secondTask.id, durationMicroseconds: 20_000_000),
            ])
        let totals = TaskTotalProbes(fixture.features.dailyTotals, taskIDs: [firstTask.id, secondTask.id])
        let lists = ObservationProbe { ViewReads.content(fixture.features) }
        fixture.advanceClock(by: 5)
        fixture.scheduler.poll?.fire()
        let poll = try await fixture.client.next()
        poll.succeed(
            TaskListTotalsRefresh(
                taskList: resources,
                rows: [
                    TaskReportTotal(taskId: firstTask.id, durationMicroseconds: 15_000_000),
                    TaskReportTotal(taskId: secondTask.id, durationMicroseconds: 20_000_000),
                ]))
        try await fixture.settled()
        assertRefreshed(fixture)
        XCTAssertEqual(totals.changed(), Set([firstTask.id]))
        XCTAssertFalse(lists.consume())
        XCTAssertEqual(fixture.features.dailyTotals.taskTotal(taskID: firstTask.id).content?.seconds, 15)
        XCTAssertEqual(fixture.features.dailyTotals.taskTotal(taskID: secondTask.id).content?.seconds, 20)
    }

    @MainActor
    func testCachedReportNotifiesAllRowsOfChangedExplanation() async throws {
        let fixture = Fixture(saved: serverSettings, reports: true)
        defer { fixture.cleanup() }
        try await fixture.start(
            TaskListResources(tasks: [firstTask, secondTask], active: nil),
            rows: [
                TaskReportTotal(taskId: firstTask.id, durationMicroseconds: 10_000_000),
                TaskReportTotal(taskId: secondTask.id, durationMicroseconds: 20_000_000),
            ])
        let totals = TaskTotalProbes(fixture.features.dailyTotals, taskIDs: [firstTask.id, secondTask.id])
        fixture.scheduler.poll?.fire()
        let poll = try await fixture.client.next()
        poll.fail(BridgeFailure(message: "Server unavailable", kind: "unavailable"))
        try await fixture.settled()
        assertRefreshed(fixture)
        XCTAssertEqual(totals.changed(), Set([firstTask.id, secondTask.id]))
        let first = fixture.features.dailyTotals.taskTotal(taskID: firstTask.id).content
        XCTAssertEqual(first?.seconds, 10)
        XCTAssertEqual(first?.explanation, fixture.features.dailyTotals.totalsExplanation)
        let second = fixture.features.dailyTotals.taskTotal(taskID: secondTask.id).content
        XCTAssertTrue(second?.explanation.contains("cached") == true)
    }

    @MainActor
    func testAddedTasksReadCurrentTotalsAndRemovedTasksStopUpdating() async throws {
        let fixture = Fixture(saved: serverSettings, reports: true)
        defer { fixture.cleanup() }
        try await fixture.start(
            TaskListResources(tasks: [firstTask, secondTask], active: nil),
            rows: [
                TaskReportTotal(taskId: firstTask.id, durationMicroseconds: 10_000_000),
                TaskReportTotal(taskId: secondTask.id, durationMicroseconds: 20_000_000),
            ])
        let removedTotal = fixture.features.dailyTotals.taskTotal(taskID: secondTask.id)
        let totals = TaskTotalProbes(fixture.features.dailyTotals, taskIDs: [firstTask.id, secondTask.id])
        let added = TaskItem(id: "task-three", name: "New task", archived: false, latestStart: nil)
        fixture.scheduler.poll?.fire()
        let poll = try await fixture.client.next()
        poll.succeed(
            TaskListTotalsRefresh(
                taskList: TaskListResources(tasks: [firstTask, added], active: nil),
                rows: [
                    TaskReportTotal(taskId: firstTask.id, durationMicroseconds: 10_000_000),
                    TaskReportTotal(taskId: added.id, durationMicroseconds: 30_000_000),
                ]))
        try await fixture.settled()
        assertRefreshed(fixture)
        XCTAssertEqual(totals.changed(), [], "A removed task's label keeps its last total.")
        XCTAssertEqual(removedTotal.content?.seconds, 20)
        let replacement = fixture.features.dailyTotals.taskTotal(taskID: secondTask.id)
        XCTAssertFalse(replacement === removedTotal, "A removed task's total must stop receiving updates.")
        XCTAssertNil(replacement.content)
        XCTAssertEqual(fixture.features.dailyTotals.taskTotal(taskID: added.id).content?.seconds, 30)
    }
}
