import XCTest
@testable import TrackerClient

final class WorklogHistoryStoreTests: XCTestCase {
    @MainActor
    func testReloadForTheSameTaskKeepsShownRowsUntilTheNextPageArrives() async {
        let history = makeStore(client: FakeClient()).history
        history.request(shownTaskID: firstTask.id)
        history.accept(HistoryPage(worklogs: [oldWorklog], nextCursor: "old-cursor", reset: false), cursor: nil)

        history.request(shownTaskID: firstTask.id)

        XCTAssertEqual(history.worklogs, [oldWorklog])
        XCTAssertEqual(history.nextCursor, "old-cursor")
        XCTAssertTrue(history.isLoading)
        history.accept(emptyPage, cursor: nil)
        XCTAssertEqual(history.worklogs, [])
        XCTAssertNil(history.nextCursor)
        XCTAssertFalse(history.isLoading)
    }

    @MainActor
    func testFailureIsRecordedOnTheConnectionAndKeepsLoadedPages() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        let (history, _, connection) = makeStore(client: fixture.client)
        connection.acceptTaskList()
        let reports = CallCount()
        connection.connectionFailed = { reports.count += 1 }
        history.loadOlder()

        history.reload()
        let first = try await fixture.client.next()
        XCTAssertEqual(first.operation, .history(task: firstTask.id, cursor: nil))
        first.succeed(HistoryPage(worklogs: [oldWorklog], nextCursor: "older", reset: false))
        try await settled(fixture, history)
        XCTAssertEqual(reports.count, 0)
        XCTAssertNil(connection.failure)

        history.loadOlder()
        XCTAssertTrue(history.isLoading)
        history.loadOlder()
        let older = try await fixture.client.next()
        XCTAssertEqual(older.operation, .history(task: firstTask.id, cursor: "older"))
        older.fail(BridgeFailure(message: "Tracker unavailable", kind: "unavailable"))
        try await settled(fixture, history)

        XCTAssertEqual(reports.count, 1)
        XCTAssertEqual(connection.failure, "Tracker unavailable")
        XCTAssertTrue(connection.stale)
        XCTAssertEqual(history.worklogs, [oldWorklog])
        XCTAssertTrue(history.unavailable)
        XCTAssertEqual(history.error, "Tracker unavailable")
        XCTAssertEqual(fixture.client.operations.count, 2)
    }

    @MainActor
    func testPageOrFailureForATaskNoLongerSelectedIsDroppedWithoutReport() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        let (history, catalog, connection) = makeStore(client: fixture.client)
        let reports = CallCount()
        connection.connectionFailed = { reports.count += 1 }
        let currentPage = HistoryPage(worklogs: [activeWorklog], nextCursor: nil, reset: false)

        history.reload()
        let stalePage = try await fixture.client.next()
        XCTAssertTrue(catalog.switchSelection(to: secondTask.id))
        history.reload()
        let current = try await fixture.client.next()
        XCTAssertEqual(stalePage.operation, .history(task: firstTask.id, cursor: nil))
        XCTAssertEqual(current.operation, .history(task: secondTask.id, cursor: nil))
        stalePage.succeed(HistoryPage(worklogs: [oldWorklog], nextCursor: "older", reset: false))
        current.succeed(currentPage)
        try await settled(fixture, history)
        XCTAssertEqual(history.worklogs, [activeWorklog])
        XCTAssertFalse(history.hasMore)

        XCTAssertTrue(catalog.switchSelection(to: firstTask.id))
        history.reload()
        let staleFailure = try await fixture.client.next()
        XCTAssertTrue(catalog.switchSelection(to: secondTask.id))
        history.reload()
        let reloaded = try await fixture.client.next()
        staleFailure.fail(BridgeFailure(message: "Tracker unavailable", kind: "unavailable"))
        reloaded.succeed(currentPage)
        try await settled(fixture, history)

        XCTAssertEqual(reports.count, 0)
        XCTAssertNil(connection.failure)
        XCTAssertEqual(history.worklogs, [activeWorklog])
        XCTAssertFalse(history.unavailable)
        XCTAssertNil(history.error)
    }

    @MainActor
    func testReloadRequestsTheSelectedTasksFirstPage() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        let (history, catalog, _) = makeStore(client: fixture.client)
        XCTAssertTrue(catalog.switchSelection(to: secondTask.id))

        history.reload()

        let page = try await fixture.client.next()
        XCTAssertEqual(page.operation, .history(task: secondTask.id, cursor: nil))
        page.succeed(HistoryPage(worklogs: [oldWorklog], nextCursor: nil, reset: false))
        try await settled(fixture, history)
        XCTAssertEqual(history.worklogs, [oldWorklog])
    }

    @MainActor
    func testLoadOlderSendsNothingWhileTheConnectionIsStale() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        let (history, _, connection) = makeStore(client: fixture.client)
        connection.acceptTaskList()
        history.reload()
        try await fixture.client.next().succeed(HistoryPage(worklogs: [oldWorklog], nextCursor: "older", reset: false))
        try await settled(fixture, history)
        connection.recordFailure(BridgeFailure(message: "Tracker unavailable", kind: "unavailable"))

        history.loadOlder()

        XCTAssertFalse(history.isLoading)
        XCTAssertFalse(fixture.client.hasPendingRequests)
        XCTAssertEqual(fixture.client.operations.count, 1)
    }

    @MainActor
    func testAcceptedTaskListThatMayChangeTheHistoryReloadsIt() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        let history = makeStore(client: fixture.client).history

        history.acceptTaskList(historyMayHaveChanged: true, connectionWasStale: false)

        XCTAssertTrue(history.isLoading)
        let page = try await fixture.client.next()
        XCTAssertEqual(page.operation, .history(task: firstTask.id, cursor: nil))
        page.succeed(emptyPage)
        try await settled(fixture, history)
    }

    /// Another client can correct, split, move or delete an older worklog without a sign in the task list.
    @MainActor
    func testAnUnchangedTaskListReloadsTheHistoryAMinuteAfterItsLastLoad() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        let (history, _, connection) = makeStore(client: fixture.client, clock: fixture.clock)
        connection.acceptTaskList()
        history.reload()
        try await fixture.client.next().succeed(emptyPage)
        try await settled(fixture, history)

        fixture.advanceClock(by: 59)
        history.acceptTaskList(historyMayHaveChanged: false, connectionWasStale: false)
        try await settled(fixture, history)
        XCTAssertEqual(fixture.client.operations.count, 1)

        fixture.advanceClock(by: 1)
        history.acceptTaskList(historyMayHaveChanged: false, connectionWasStale: false)
        let reload = try await fixture.client.next()
        XCTAssertEqual(reload.operation, .history(task: firstTask.id, cursor: nil))
        reload.succeed(HistoryPage(worklogs: [oldWorklog], nextCursor: "older", reset: false))
        try await settled(fixture, history)

        history.loadOlder()
        let older = try await fixture.client.next()
        fixture.advanceClock(by: 60)
        history.acceptTaskList(historyMayHaveChanged: false, connectionWasStale: false)
        older.succeed(HistoryPage(worklogs: [oldestWorklog], nextCursor: nil, reset: false))
        try await settled(fixture, history)
        XCTAssertEqual(
            history.worklogs, [oldWorklog, oldestWorklog], "The age alone doesn't drop the page the user asked for.")
    }

    @MainActor
    func testAReloadKeepsTheOlderPagesThatTheUserLoaded() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        let (history, _, connection) = makeStore(client: fixture.client)
        connection.acceptTaskList()
        history.reload()
        try await fixture.client.next().succeed(
            HistoryPage(worklogs: [oldWorklog], nextCursor: "page-two", reset: false))
        try await settled(fixture, history)
        history.loadOlder()
        try await fixture.client.next().succeed(
            HistoryPage(worklogs: [oldestWorklog], nextCursor: "page-three", reset: false))
        try await settled(fixture, history)

        history.acceptTaskList(historyMayHaveChanged: true, connectionWasStale: false)
        try await fixture.client.next().succeed(
            HistoryPage(worklogs: [activeWorklog], nextCursor: "new-two", reset: false))
        let second = try await fixture.client.next()
        XCTAssertEqual(second.operation, .history(task: firstTask.id, cursor: "new-two"))
        XCTAssertEqual(history.worklogs, [oldWorklog, oldestWorklog], "The rows stay until every page arrived.")
        second.succeed(HistoryPage(worklogs: [oldWorklog], nextCursor: "new-three", reset: false))
        try await settled(fixture, history)

        XCTAssertEqual(history.worklogs, [activeWorklog, oldWorklog])
        XCTAssertEqual(history.nextCursor, "new-three", "The reload stops once it shows as many rows as before.")
    }

    /// The tracker answers with the first page again when the history changed between two pages.
    @MainActor
    func testAReloadStartsOverWhenTheHistoryChangesBetweenItsPages() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        let history = makeStore(client: fixture.client).history
        history.accept(HistoryPage(worklogs: [oldWorklog, oldestWorklog], nextCursor: nil, reset: false), cursor: nil)

        history.reload()
        try await fixture.client.next().succeed(
            HistoryPage(worklogs: [oldWorklog], nextCursor: "page-two", reset: false))
        try await fixture.client.next().succeed(
            HistoryPage(worklogs: [activeWorklog], nextCursor: "new-two", reset: true))
        let second = try await fixture.client.next()
        XCTAssertEqual(second.operation, .history(task: firstTask.id, cursor: "new-two"))
        second.succeed(HistoryPage(worklogs: [oldWorklog], nextCursor: nil, reset: false))
        try await settled(fixture, history)

        XCTAssertEqual(history.worklogs, [activeWorklog, oldWorklog])
    }

    /// A click on "Load older worklogs" can be the first request that meets another client's change.
    @MainActor
    func testAnOlderPageRequestThatFindsAChangedHistoryKeepsTheLoadedRowsAndAddsMore() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        let (history, _, connection) = makeStore(client: fixture.client)
        connection.acceptTaskList()
        history.accept(
            HistoryPage(worklogs: [oldWorklog, oldestWorklog], nextCursor: "page-three", reset: false), cursor: nil)

        history.loadOlder()
        try await fixture.client.next().succeed(
            HistoryPage(worklogs: [activeWorklog], nextCursor: "new-two", reset: true))
        try await fixture.client.next().succeed(
            HistoryPage(worklogs: [oldWorklog], nextCursor: "new-three", reset: false))
        let third = try await fixture.client.next()
        XCTAssertEqual(third.operation, .history(task: firstTask.id, cursor: "new-three"))
        third.succeed(HistoryPage(worklogs: [oldestWorklog], nextCursor: nil, reset: false))
        try await settled(fixture, history)

        XCTAssertEqual(history.worklogs, [activeWorklog, oldWorklog, oldestWorklog])
    }

    @MainActor
    func testAcceptedTaskListAfterAStaleConnectionReloadsAFailedHistoryWithoutShowingItAsLoading() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        let history = makeStore(client: fixture.client).history
        history.fail(BridgeFailure(message: "Tracker unavailable", kind: "unavailable"))

        history.acceptTaskList(historyMayHaveChanged: false, connectionWasStale: true)

        XCTAssertFalse(history.isLoading, "The empty history's label would flicker with each reload.")
        let page = try await fixture.client.next()
        XCTAssertEqual(page.operation, .history(task: firstTask.id, cursor: nil))
        page.succeed(emptyPage)
        try await settled(fixture, history)
        XCTAssertNil(history.error)
    }

    @MainActor
    func testAcceptedTaskListKeepsAFailedHistoryWhileTheConnectionWasCurrent() async {
        let history = makeStore(client: FakeClient()).history
        history.fail(BridgeFailure(message: "History unavailable", kind: "unavailable"))

        history.acceptTaskList(historyMayHaveChanged: false, connectionWasStale: false)

        XCTAssertTrue(history.unavailable)
        XCTAssertEqual(history.error, "History unavailable")
        // A reload would mark the history as loading before it sends the request.
        XCTAssertFalse(history.isLoading)
    }

    @MainActor
    func testTheHistoryShowsTheConnectionFailureUnlessAPageRequestFailed() async {
        let (history, _, connection) = makeStore(client: FakeClient())
        connection.recordFailure(BridgeFailure(message: "Tracker unavailable", kind: "unavailable"))

        XCTAssertNil(history.error)
        XCTAssertFalse(history.unavailable, "Only a failed page request offers to retry the history.")
        XCTAssertEqual(history.shownError, "Tracker unavailable")
        history.fail(BridgeFailure(message: "History unavailable"))
        XCTAssertEqual(history.shownError, "History unavailable", "The page request's own error comes first.")

        history.accept(emptyPage, cursor: nil)
        connection.acceptTaskList()

        XCTAssertNil(history.shownError)
    }

    @MainActor
    private func makeStore(
        client: FakeClient, clock: FakeClock = FakeClock()
    ) -> (history: WorklogHistoryStore, catalog: TaskCatalogStore, connection: ConnectionStore) {
        let catalog = TaskCatalogStore()
        // Selects the first task.
        _ = catalog.acceptTaskList([firstTask, secondTask], previousActive: nil, active: nil)
        let connection = ConnectionStore(settings: .local)
        let history = WorklogHistoryStore(
            client: client, rules: FakeWorklogRules(), clock: clock,
            navigation: NavigationStore(catalog: catalog), connection: connection)
        // Holds the shown task, as the history's observation would a turn later.
        history.request(shownTaskID: firstTask.id)
        return (history, catalog, connection)
    }

    @MainActor
    private func settled(_ fixture: Fixture, _ history: WorklogHistoryStore) async throws {
        let finished = Task { @MainActor in
            while (fixture.client.hasPendingRequests || history.isLoading) && !Task.isCancelled {
                await Task.yield()
            }
        }
        try await fixture.taskValue(finished)
    }
}

private let oldestWorklog = WorklogItem(
    id: "worklog-oldest", taskId: "task-one", start: "2024-12-29T09:00:00.000Z", end: "2024-12-29T10:00:00.000Z")
