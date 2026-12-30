import Foundation
import XCTest
@testable import TrackerClient

final class WorklogMoveTests: XCTestCase {
    private let precise = WorklogItem(
        id: "precise", taskId: firstTask.id,
        start: "2024-12-30T09:00:12.123456Z", end: "2024-12-30T10:00:45.654321Z")
    private let resources = TaskListResources(tasks: [firstTask, secondTask], active: nil)

    @MainActor
    private func open(
        _ fixture: Fixture, worklog: WorklogItem? = nil, candidates: [TaskItem]? = nil
    ) async throws -> WorklogItem {
        let log = worklog ?? precise
        try await fixture.start(
            TaskListResources(
                tasks: [firstTask, secondTask, thirdTask, fourthTask], active: log.end == nil ? log : nil))
        if log.end != nil {
            fixture.features.worklogHistory.reload()
            let page = try await fixture.client.next()
            page.succeed(HistoryPage(worklogs: [log], nextCursor: "older", reset: false))
            try await fixture.settled()
        }
        fixture.worklogMove.open(worklog: log)
        XCTAssertEqual(fixture.worklogMove.sourceTitle, firstTask.name)
        XCTAssertTrue(fixture.worklogMove.isSearching)
        let search = try await fixture.client.next()
        XCTAssertEqual(search.operation, .candidates(source: firstTask.id, query: ""))
        try await loadCandidates(fixture, search, candidates)
        return log
    }

    @MainActor
    private func searchFinished(_ fixture: Fixture) async throws {
        try await fixture.waitUntil("the search result") { !fixture.worklogMove.isSearching }
    }

    /// Answers a candidate search and waits until the store shows the result.
    @MainActor
    private func loadCandidates(
        _ fixture: Fixture, _ request: FakeClient.Request, _ values: [TaskItem]? = nil
    ) async throws {
        request.found((values ?? [secondTask]).map(\.id))
        try await searchFinished(fixture)
    }

    @MainActor
    private func finishHistory(_ fixture: Fixture, rows: [WorklogItem] = []) async throws {
        let history = try await fixture.client.next()
        XCTAssertEqual(history.operation, .history(task: firstTask.id, cursor: nil))
        try await fixture.update("the reloaded history") {
            history.succeed(HistoryPage(worklogs: rows, nextCursor: nil, reset: false))
        } until: {
            !fixture.features.worklogHistory.isLoading
        }
    }

    @MainActor
    private func moves(_ fixture: Fixture) -> Int {
        fixture.client.operations.filter {
            if case .move = $0 { return true }
            return false
        }.count
    }

    @MainActor
    private func searches(_ fixture: Fixture) -> Int {
        fixture.client.operations.filter {
            if case .candidates = $0 { return true }
            return false
        }.count
    }

    @MainActor
    func testSuccessfulMoveClosesTheEditorBeforeReloadingAndTheRowLeavesAfterTheHistoryReload() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        let log = try await open(fixture)
        fixture.features.worklogHistory.reload()
        let initial = try await fixture.client.next()
        initial.succeed(HistoryPage(worklogs: [log, oldWorklog], nextCursor: "older", reset: false))
        try await fixture.settled()
        XCTAssertTrue(fixture.worklogMove.canSubmit)
        fixture.worklogMove.submit()
        let command = try await fixture.client.next()
        XCTAssertEqual(command.operation, .move(expected: log, destination: secondTask.id))
        let moved = WorklogItem(id: log.id, taskId: secondTask.id, start: log.start, end: log.end)
        command.moved(worklog: moved)
        let reload = try await fixture.client.next()
        XCTAssertEqual(reload.operation, .refresh(fixture.features.connection.settings))
        XCTAssertFalse(fixture.worklogMove.isPresented)
        XCTAssertEqual(fixture.features.worklogHistory.worklogs, [log, oldWorklog])
        reload.succeed(resources)
        let history = try await fixture.client.next()
        XCTAssertEqual(history.operation, .history(task: firstTask.id, cursor: nil))
        XCTAssertEqual(fixture.features.worklogHistory.worklogs, [log, oldWorklog])
        XCTAssertTrue(fixture.features.worklogHistory.isLoading)
        history.succeed(HistoryPage(worklogs: [oldWorklog], nextCursor: nil, reset: false))
        try await fixture.settled()
        XCTAssertEqual(fixture.features.worklogHistory.worklogs, [oldWorklog])
        XCTAssertEqual(
            Array(fixture.client.operations.suffix(3)),
            [
                command.operation, .refresh(fixture.features.connection.settings),
                .history(task: firstTask.id, cursor: nil),
            ])
    }

    @MainActor
    func testFailedHistoryReloadAfterMoveKeepsShownRowsAndMarksHistoryUnavailable() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        let log = try await open(fixture)
        fixture.worklogMove.submit()
        let command = try await fixture.client.next()
        let moved = WorklogItem(id: log.id, taskId: secondTask.id, start: log.start, end: log.end)
        command.moved(worklog: moved, resources: resources)
        let history = try await fixture.client.next()
        XCTAssertFalse(fixture.worklogMove.isPresented)
        XCTAssertEqual(fixture.features.worklogHistory.worklogs, [log])
        XCTAssertTrue(fixture.features.worklogHistory.isLoading)
        history.fail(BridgeFailure(message: "History unavailable"))
        try await fixture.settled()
        XCTAssertEqual(fixture.features.worklogHistory.worklogs, [log])
        XCTAssertTrue(fixture.features.worklogHistory.unavailable)
        XCTAssertFalse(fixture.features.worklogHistory.isLoading)
        XCTAssertEqual(moves(fixture), 1)
    }

    @MainActor
    func testMoveKeepsSelectedDestinationRowsUntilTheHistoryReloadReplacesThem() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        let log = try await open(fixture, worklog: activeWorklog)
        fixture.features.navigation.showTask(id: secondTask.id)
        let destination = try await fixture.client.next()
        let retained = WorklogItem(
            id: "destination-history", taskId: secondTask.id,
            start: oldWorklog.start, end: oldWorklog.end)
        destination.succeed(HistoryPage(worklogs: [retained], nextCursor: "old-destination", reset: false))
        try await fixture.settled()
        fixture.worklogMove.submit()
        let command = try await fixture.client.next()
        let moved = WorklogItem(id: log.id, taskId: secondTask.id, start: log.start, end: nil)
        command.moved(worklog: moved, resources: TaskListResources(tasks: [firstTask, secondTask], active: moved))
        let history = try await fixture.client.next()
        XCTAssertEqual(history.operation, .history(task: secondTask.id, cursor: nil))
        XCTAssertEqual(fixture.features.worklogHistory.worklogs, [retained])
        XCTAssertEqual(fixture.features.worklogHistory.nextCursor, "old-destination")
        XCTAssertTrue(fixture.features.worklogHistory.isLoading)
        history.succeed(HistoryPage(worklogs: [moved, retained], nextCursor: "new-destination", reset: false))
        try await fixture.settled()
        XCTAssertEqual(fixture.features.worklogHistory.worklogs, [moved, retained])
        XCTAssertEqual(fixture.features.worklogHistory.nextCursor, "new-destination")
        XCTAssertTrue(fixture.features.worklogHistory.hasMore)
    }

    @MainActor
    func testSwitchingTasksKeepsTheDestinationAndMovesTheStoppedWorklog() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        let log = try await open(fixture, worklog: activeWorklog)
        fixture.worklogMove.setQuery("o")
        try await loadCandidates(fixture, try await fixture.client.next(), [secondTask, thirdTask])
        fixture.worklogMove.select(taskID: thirdTask.id)

        fixture.features.tracking.startTracking(taskID: secondTask.id)
        let start = try await fixture.client.next()
        let end = "2025-01-01T00:00:00.123456Z"
        let started = WorklogItem(id: "started", taskId: secondTask.id, start: end, end: nil)
        // Another client changed the start as well. The server has to refuse the move, so the dialog keeps its own.
        let stopped = WorklogItem(id: log.id, taskId: log.taskId, start: "2024-12-31T23:35:00.000000Z", end: end)
        start.succeed(TaskListResources(tasks: [firstTask, secondTask, thirdTask], active: started), stopped: stopped)
        try await fixture.waitUntil("the end in the dialog") { fixture.worklogMove.original?.end == end }
        XCTAssertEqual(fixture.worklogMove.query, "o")

        fixture.worklogMove.submit()
        var command = try await fixture.client.next()
        while case .history = command.operation { command = try await fixture.client.next() }
        XCTAssertEqual(
            command.operation,
            .move(
                expected: WorklogItem(id: log.id, taskId: log.taskId, start: log.start, end: end),
                destination: thirdTask.id))
    }

    @MainActor
    func testAStoppedWorklogChangesOnlyTheOpenDialogThatShowsIt() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        let log = try await open(fixture, worklog: activeWorklog)
        let move = fixture.worklogMove
        let end = "2025-01-01T00:00:00.123456Z"
        move.acceptStopped(WorklogItem(id: "other", taskId: log.taskId, start: log.start, end: end))
        XCTAssertEqual(move.original, log)

        move.cancel()
        move.acceptStopped(WorklogItem(id: log.id, taskId: log.taskId, start: log.start, end: end))
        XCTAssertEqual(move.original, log, "The content stays during the dismissal.")
    }

    @MainActor
    func testRunningMoveKeepsIdentityStartAndElapsedTime() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        let log = try await open(fixture, worklog: activeWorklog)
        let elapsed = fixture.features.tracking.elapsed()
        fixture.worklogMove.submit()
        let command = try await fixture.client.next()
        let moved = WorklogItem(id: log.id, taskId: secondTask.id, start: log.start, end: nil)
        command.moved(worklog: moved, resources: TaskListResources(tasks: [firstTask, secondTask], active: moved))
        try await finishHistory(fixture)
        XCTAssertEqual(fixture.features.tracking.active, moved)
        XCTAssertEqual(fixture.features.tracking.elapsed(), elapsed)
        XCTAssertEqual(fixture.features.menuSources.read().runningTaskName, secondTask.name)
    }

    @MainActor
    func testEachQuerySendsASearchAndOutdatedResponsesAreIgnored() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        _ = try await open(fixture)
        fixture.worklogMove.setQuery("s")
        let first = try await fixture.client.next()
        XCTAssertEqual(first.operation, .candidates(source: firstTask.id, query: "s"))
        fixture.worklogMove.setQuery("se")
        let second = try await fixture.client.next()
        XCTAssertEqual(second.operation, .candidates(source: firstTask.id, query: "se"))
        fixture.worklogMove.setQuery("second")
        let latest = try await fixture.client.next()
        XCTAssertEqual(latest.operation, .candidates(source: firstTask.id, query: "second"))
        XCTAssertEqual(fixture.client.maximumOutstandingRequests, 3)
        XCTAssertNil(fixture.worklogMove.selectedTaskID)
        XCTAssertFalse(fixture.worklogMove.canSubmit)

        first.found([thirdTask.id])
        try await fixture.replyHandled()
        XCTAssertTrue(fixture.worklogMove.isSearching)
        XCTAssertEqual(fixture.worklogMove.destinationGroups.taskIDs, [secondTask.id])
        XCTAssertNil(fixture.worklogMove.selectedTaskID)

        try await loadCandidates(fixture, latest)
        XCTAssertEqual(fixture.worklogMove.selectedTaskID, secondTask.id)
        second.found([thirdTask.id])
        try await fixture.replyHandled()
        XCTAssertEqual(fixture.worklogMove.destinationGroups.taskIDs, [secondTask.id])
        XCTAssertEqual(fixture.worklogMove.selectedTaskID, secondTask.id)
        XCTAssertNil(fixture.worklogMove.error)
        XCTAssertTrue(fixture.worklogMove.canSubmit)
        XCTAssertFalse(fixture.client.operations.dropFirst(2).contains(.refresh(fixture.features.connection.settings)))
    }

    @MainActor
    func testOutdatedSearchFailureDoesNotReplaceTheLatestResult() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        try await fixture.start(TaskListResources(tasks: [firstTask, secondTask], active: activeWorklog))
        fixture.worklogMove.open(worklog: activeWorklog)
        let opening = try await fixture.client.next()
        XCTAssertEqual(opening.operation, .candidates(source: firstTask.id, query: ""))
        fixture.worklogMove.setQuery("latest")
        let search = try await fixture.client.next()
        XCTAssertEqual(search.operation, .candidates(source: firstTask.id, query: "latest"))
        opening.fail(BridgeFailure(message: "Outdated failure"))
        try await fixture.replyHandled()
        XCTAssertNil(fixture.worklogMove.error)
        XCTAssertTrue(fixture.worklogMove.isSearching)
        search.fail(BridgeFailure(message: "Search failed"))
        try await searchFinished(fixture)
        XCTAssertEqual(fixture.worklogMove.error, "Search failed")
        XCTAssertTrue(fixture.worklogMove.canEdit)
        XCTAssertFalse(fixture.worklogMove.canSubmit)
    }

    @MainActor
    func testSearchRetainsCandidatesButBlocksSelectionUntilFreshResultsArrive() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        _ = try await open(fixture)
        fixture.worklogMove.setQuery("Another destination")
        let search = try await fixture.client.next()
        XCTAssertEqual(search.operation, .candidates(source: firstTask.id, query: "Another destination"))
        fixture.worklogMove.setQuery("Another destination")
        XCTAssertEqual(searches(fixture), 2)
        XCTAssertEqual(fixture.worklogMove.destinationGroups.taskIDs, [secondTask.id])
        XCTAssertTrue(fixture.worklogMove.isSearching)
        XCTAssertNil(fixture.worklogMove.selectedTaskID)
        XCTAssertFalse(fixture.worklogMove.canSubmit)
        fixture.worklogMove.select(taskID: secondTask.id)
        fixture.worklogMove.moveSelection(by: 1)
        XCTAssertNil(fixture.worklogMove.selectedTaskID)
        fixture.worklogMove.submit()
        XCTAssertEqual(moves(fixture), 0)
        search.fail(BridgeFailure(message: "Search unavailable"))
        try await searchFinished(fixture)
        XCTAssertEqual(fixture.worklogMove.destinationGroups.taskIDs, [])
        XCTAssertFalse(fixture.worklogMove.isSearching)
        XCTAssertFalse(fixture.worklogMove.canSubmit)
    }

    @MainActor
    func testSearchIsSentWhileAPollRuns() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        let running = TaskListResources(tasks: [firstTask, secondTask], active: activeWorklog)
        try await fixture.start(running)
        fixture.sync.refresh()
        let poll = try await fixture.client.next()
        XCTAssertTrue(fixture.features.presentationGate.canPresent)
        fixture.worklogMove.open(worklog: activeWorklog)
        let search = try await fixture.client.next()
        XCTAssertEqual(search.operation, .candidates(source: firstTask.id, query: ""))
        XCTAssertEqual(fixture.client.maximumOutstandingRequests, 2)
        try await loadCandidates(fixture, search)
        XCTAssertTrue(fixture.worklogMove.canSubmit)
        try await fixture.update("the poll result") { poll.succeed(running) }
        XCTAssertTrue(fixture.worklogMove.canSubmit)
        XCTAssertEqual(fixture.worklogMove.selectedTaskID, secondTask.id)
    }

    @MainActor
    func testSearchFailureCanBeRetriedAndEmptyResultsCannotSubmit() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        _ = try await open(fixture)
        fixture.worklogMove.setQuery("missing")
        let search = try await fixture.client.next()
        search.fail(BridgeFailure(message: "Search unavailable"))
        try await searchFinished(fixture)
        XCTAssertEqual(fixture.worklogMove.error, "Search unavailable")
        XCTAssertTrue(fixture.worklogMove.canEdit)
        XCTAssertFalse(fixture.worklogMove.canSubmit)
        fixture.worklogMove.retryCandidates()
        XCTAssertNil(fixture.worklogMove.error)
        let retry = try await fixture.client.next()
        XCTAssertEqual(retry.operation, .candidates(source: firstTask.id, query: "missing"))
        try await loadCandidates(fixture, retry, [])
        XCTAssertFalse(fixture.worklogMove.isSearching)
        XCTAssertNil(fixture.worklogMove.error)
        XCTAssertFalse(fixture.worklogMove.canSubmit)
        XCTAssertEqual(
            fixture.client.operations.filter { $0 == .refresh(fixture.features.connection.settings) }.count, 0)
    }

    @MainActor
    func testFailureShowsServerMessageKeepsSelectionReloadsAndResubmitSendsANewMove() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        let log = try await open(fixture)
        fixture.worklogMove.submit()
        let command = try await fixture.client.next()
        command.fail(BridgeFailure(message: "The destination task is archived.", kind: "validation"))
        let reload = try await fixture.client.next()
        XCTAssertEqual(reload.operation, .refresh(fixture.features.connection.settings))
        XCTAssertFalse(fixture.worklogMove.isSubmitting)
        XCTAssertEqual(fixture.worklogMove.error, "The destination task is archived.")
        let archived = TaskItem(id: secondTask.id, name: secondTask.name, archived: true, latestStart: nil)
        reload.succeed(TaskListResources(tasks: [firstTask, archived], active: nil))
        try await finishHistory(fixture, rows: [log])

        XCTAssertEqual(fixture.features.taskCatalog.tasks, [firstTask, archived])
        XCTAssertTrue(fixture.worklogMove.isPresented)
        XCTAssertEqual(fixture.worklogMove.original, log)
        XCTAssertEqual(fixture.worklogMove.selectedTaskID, secondTask.id)
        XCTAssertEqual(fixture.worklogMove.error, "The destination task is archived.")
        XCTAssertTrue(fixture.worklogMove.canEdit)
        XCTAssertTrue(fixture.worklogMove.canSubmit)
        XCTAssertFalse(fixture.features.connection.stale)

        fixture.worklogMove.submit()
        XCTAssertNil(fixture.worklogMove.error)
        let retry = try await fixture.client.next()
        XCTAssertEqual(retry.operation, .move(expected: log, destination: secondTask.id))
        XCTAssertEqual(moves(fixture), 2)
    }

    @MainActor
    func testUnavailableAndProtocolWriteFailuresKeepTheMoveEditable() async throws {
        for kind in ["unavailable", "protocol"] {
            let fixture = Fixture()
            defer { fixture.cleanup() }
            let log = try await open(fixture, worklog: activeWorklog)
            fixture.worklogMove.submit()
            let command = try await fixture.client.next()
            command.fail(BridgeFailure(message: "Move response unavailable", kind: kind))
            let reload = try await fixture.client.next()
            XCTAssertEqual(reload.operation, .refresh(fixture.features.connection.settings), kind)
            reload.succeed(TaskListResources(tasks: [firstTask, secondTask], active: log))
            try await finishHistory(fixture)

            XCTAssertTrue(fixture.worklogMove.canEdit, kind)
            XCTAssertTrue(fixture.worklogMove.canSubmit, kind)
            XCTAssertEqual(fixture.worklogMove.original, log, kind)
            XCTAssertEqual(fixture.worklogMove.error, "Move response unavailable", kind)
        }
    }

    @MainActor
    func testUncertainFailureAsksTheUserToCheckTheReloadedData() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        let log = try await open(fixture)
        fixture.worklogMove.submit()
        let command = try await fixture.client.next()
        command.fail(BridgeFailure(message: "Response lost", uncertain: true))
        let reload = try await fixture.client.next()
        XCTAssertEqual(reload.operation, .refresh(fixture.features.connection.settings))
        reload.succeed(resources)
        try await finishHistory(fixture)

        XCTAssertEqual(fixture.features.worklogHistory.worklogs, [])
        XCTAssertTrue(fixture.worklogMove.isPresented)
        XCTAssertEqual(fixture.worklogMove.original, log)
        XCTAssertEqual(
            fixture.worklogMove.error,
            "Could not confirm the change. Check the reloaded data before trying again. Response lost")
        XCTAssertTrue(fixture.worklogMove.canEdit)
        XCTAssertTrue(fixture.worklogMove.canSubmit)
        XCTAssertEqual(fixture.worklogMove.selectedTaskID, secondTask.id)
        XCTAssertFalse(fixture.features.connection.stale)
        XCTAssertEqual(moves(fixture), 1)
    }

    @MainActor
    func testFailedReloadAfterRejectedMoveKeepsTheMoveAndMarksConnectionStale() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        let log = try await open(fixture, worklog: activeWorklog)
        fixture.worklogMove.submit()
        let command = try await fixture.client.next()
        command.fail(BridgeFailure(message: "Move rejected", kind: "conflict"))
        let reload = try await fixture.client.next()
        reload.fail(BridgeFailure(message: "Server offline", kind: "unavailable"))
        let history = try await fixture.client.next()
        history.fail(BridgeFailure(message: "Server offline", kind: "unavailable"))
        try await fixture.settled()

        XCTAssertTrue(fixture.features.connection.stale)
        XCTAssertEqual(fixture.features.connection.statusText, "Unavailable")
        XCTAssertEqual(fixture.worklogMove.error, "Move rejected")
        XCTAssertEqual(fixture.worklogMove.original, log)
        XCTAssertTrue(fixture.worklogMove.canSubmit)
        XCTAssertEqual(fixture.features.tracking.active, log)
    }

    @MainActor
    func testCorrectionWaitsUntilTheMoveDialogCloses() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        let log = try await open(fixture, worklog: activeWorklog)
        fixture.features.worklogHistory.reload()
        let page = try await fixture.client.next()
        page.succeed(HistoryPage(worklogs: [precise], nextCursor: nil, reset: false))
        try await fixture.settled()
        fixture.worklogMove.submit()
        let move = try await fixture.client.next()
        XCTAssertEqual(move.operation, .move(expected: log, destination: secondTask.id))
        XCTAssertTrue(fixture.worklogMove.isSubmitting)
        XCTAssertFalse(fixture.worklogMove.canSubmit)
        XCTAssertFalse(fixture.worklogMove.canEdit)
        fixture.worklogMove.submit()
        fixture.worklogMove.cancel()
        XCTAssertTrue(fixture.worklogMove.isPresented)
        XCTAssertTrue(fixture.trackingAvailability.canStop)
        XCTAssertFalse(fixture.features.presentationGate.canPresent)
        fixture.worklogCorrection.open(worklog: precise)
        XCTAssertFalse(fixture.worklogCorrection.isPresented)

        let moved = WorklogItem(id: log.id, taskId: secondTask.id, start: log.start, end: nil)
        let afterMove = TaskListResources(tasks: [firstTask, secondTask], active: moved)
        move.moved(worklog: moved, resources: afterMove)
        try await finishHistory(fixture, rows: [precise])
        XCTAssertFalse(fixture.worklogMove.isPresented)
        XCTAssertEqual(fixture.features.tracking.active, moved)
        XCTAssertEqual(moves(fixture), 1)
        XCTAssertTrue(fixture.features.presentationGate.canPresent)
        fixture.worklogCorrection.open(worklog: precise)
        XCTAssertTrue(fixture.worklogCorrection.isPresented)
    }

    @MainActor
    func testOpeningWhileTheMoverIsPresentedKeepsTheDraft() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        let log = try await open(fixture)
        fixture.worklogMove.setQuery("task")
        let search = try await fixture.client.next()
        try await loadCandidates(fixture, search, [secondTask, thirdTask])
        fixture.worklogMove.select(taskID: thirdTask.id)
        let operations = fixture.client.operations.count

        fixture.worklogMove.open(worklog: log)
        fixture.worklogMove.open(worklog: oldWorklog)

        XCTAssertEqual(fixture.client.operations.count, operations)
        XCTAssertEqual(fixture.worklogMove.original, log)
        XCTAssertEqual(fixture.worklogMove.query, "task")
        XCTAssertEqual(fixture.worklogMove.destinationGroups.taskIDs, [secondTask.id, thirdTask.id])
        XCTAssertEqual(fixture.worklogMove.selectedTaskID, thirdTask.id)
        XCTAssertTrue(fixture.worklogMove.canSubmit)
    }

    @MainActor
    func testCandidateChangesDoNotRedrawHistory() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        _ = try await open(fixture)
        let content = ObservationProbe { ViewReads.content(fixture.features) }
        let move = ObservationProbe { ViewReads.worklogMove(fixture.features) }
        fixture.worklogMove.setQuery("second")
        let search = try await fixture.client.next()
        try await loadCandidates(fixture, search)
        fixture.worklogMove.cancel()
        XCTAssertTrue(move.consume())
        XCTAssertFalse(content.consume())
    }

    @MainActor
    func testClosedDialogKeepsItsContentUntilTheNextOpenAndSendsNothing() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        let log = try await open(fixture)
        fixture.worklogMove.setQuery("second")
        let search = try await fixture.client.next()
        try await loadCandidates(fixture, search)
        let operations = fixture.client.operations.count

        fixture.worklogMove.cancel()

        XCTAssertFalse(fixture.worklogMove.isPresented)
        XCTAssertEqual(fixture.worklogMove.original, log)
        XCTAssertEqual(fixture.worklogMove.sourceTitle, firstTask.name)
        XCTAssertEqual(fixture.worklogMove.query, "second")
        XCTAssertEqual(fixture.worklogMove.destinationGroups.taskIDs, [secondTask.id])
        XCTAssertEqual(fixture.worklogMove.selectedTaskID, secondTask.id)
        XCTAssertFalse(fixture.worklogMove.canEdit)
        XCTAssertFalse(fixture.worklogMove.canSubmit)
        fixture.worklogMove.setQuery("Hidden query")
        fixture.worklogMove.retryCandidates()
        fixture.worklogMove.submit()
        XCTAssertEqual(fixture.worklogMove.query, "second")
        XCTAssertEqual(fixture.client.operations.count, operations)

        fixture.worklogMove.open(worklog: log)

        XCTAssertTrue(fixture.worklogMove.isPresented)
        XCTAssertEqual(fixture.worklogMove.query, "")
        XCTAssertEqual(fixture.worklogMove.destinationGroups.taskIDs, [])
        XCTAssertNil(fixture.worklogMove.selectedTaskID)
        XCTAssertTrue(fixture.worklogMove.isSearching)
        let reopened = try await fixture.client.next()
        XCTAssertEqual(reopened.operation, .candidates(source: firstTask.id, query: ""))
    }

    @MainActor
    func testSourceTaskMissingFromTheCatalogShowsAnUnknownTask() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        let running = WorklogItem(id: "running", taskId: "gone", start: activeWorklog.start, end: nil)
        try await fixture.start(TaskListResources(tasks: [firstTask], active: running))
        fixture.worklogMove.open(worklog: running)
        XCTAssertEqual(fixture.worklogMove.sourceTitle, "Unknown task")
        let search = try await fixture.client.next()
        XCTAssertEqual(search.operation, .candidates(source: "gone", query: ""))
    }

    @MainActor
    func testSelectingADestinationClearsTheWriteError() async throws {
        let selections: [@MainActor (Fixture) -> Void] = [
            { $0.worklogMove.select(taskID: secondTask.id) },
            { $0.worklogMove.moveSelection(by: 1) },
        ]
        for select in selections {
            let fixture = Fixture()
            defer { fixture.cleanup() }
            _ = try await open(fixture)
            fixture.worklogMove.submit()
            let command = try await fixture.client.next()
            command.fail(BridgeFailure(message: "Move rejected", kind: "conflict"))
            let reload = try await fixture.client.next()
            reload.succeed(resources)
            try await finishHistory(fixture)
            XCTAssertEqual(fixture.worklogMove.error, "Move rejected")
            select(fixture)
            XCTAssertNil(fixture.worklogMove.error)
        }
    }

    /// Two tasks with the same name in different projects, one more task per kind, and the source in Acme. Globex was
    /// tracked last, so the sidebar shows it first.
    @MainActor
    private func openWithProjects(_ fixture: Fixture) async throws {
        let acme = ProjectItem(id: "acme", name: "Acme", archived: false)
        let globex = ProjectItem(id: "globex", name: "Globex", archived: false)
        func task(_ id: String, _ name: String, _ latestStart: String?, project: String?) -> TaskItem {
            TaskItem(id: id, name: name, archived: false, latestStart: latestStart, projectId: project)
        }
        let tasks = [
            task(firstTask.id, "First task", "2024-12-20T09:00:00.000Z", project: "acme"),
            task("acme-review", "Code review", "2024-12-21T09:00:00.000Z", project: "acme"),
            task("globex-review", "Code review", "2024-12-22T09:00:00.000Z", project: "globex"),
            task("inbox", "Inbox", "2024-12-23T09:00:00.000Z", project: nil),
        ]
        try await fixture.start(TaskListResources(tasks: tasks, projects: [acme, globex], active: nil))
        fixture.worklogMove.open(worklog: precise)
        try await fixture.client.next().found(["inbox", "globex-review", "acme-review"])
        try await searchFinished(fixture)
    }

    @MainActor
    func testDestinationsStandBelowTheirProjectsInTheSidebarsOrder() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        try await openWithProjects(fixture)
        let move = fixture.worklogMove

        XCTAssertEqual(move.sourceTitle, "First task · Acme")
        XCTAssertEqual(move.destinationGroups.map(\.heading), ["Globex", "Acme", "No project"])
        XCTAssertEqual(
            move.destinationGroups.map { $0.destinations.map(\.id) },
            [["globex-review"], ["acme-review"], ["inbox"]])
        XCTAssertEqual(Set(move.destinationGroups.map(\.id)).count, 3, "The list mixes up groups with the same ID.")
        // The first row of the list, not the best match, is selected, and the arrow keys follow the shown order.
        XCTAssertEqual(move.selectedTaskID, "globex-review")
        move.moveSelection(by: 1)
        XCTAssertEqual(move.selectedTaskID, "acme-review")
        move.moveSelection(by: 1)
        XCTAssertEqual(move.selectedTaskID, "inbox")

        // Another client renames a project while the dialog is open.
        fixture.features.projects.acceptTaskList(projects: [
            ProjectItem(id: "acme", name: "Acme", archived: false),
            ProjectItem(id: "globex", name: "Initech", archived: false),
        ])
        XCTAssertEqual(move.destinationGroups.map(\.heading), ["Initech", "Acme", "No project"])
        XCTAssertEqual(move.selectedTaskID, "inbox")

        // The core would look for the space in the tasks' names and hide most of them.
        move.setQuery(" ")
        let search = try await fixture.client.next()
        XCTAssertEqual(search.operation, .candidates(source: firstTask.id, query: ""))
        search.found(["inbox", "globex-review"])
        try await searchFinished(fixture)
        XCTAssertEqual(move.destinationGroups.map(\.heading), ["Initech", "No project"])

        // As after a switch to another database.
        _ = fixture.features.taskCatalog.acceptTaskList([secondTask], previousActive: nil, active: nil)
        XCTAssertEqual(move.destinationGroups, [])
        XCTAssertFalse(move.canSubmit)
    }

    @MainActor
    func testATypedSearchKeepsTheRankingAndNamesTheProjects() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        try await openWithProjects(fixture)
        let move = fixture.worklogMove
        move.setQuery("e")
        let search = try await fixture.client.next()
        XCTAssertEqual(search.operation, .candidates(source: firstTask.id, query: "e"))
        XCTAssertEqual(move.destinationGroups.count, 3, "The groups stay until the search answers.")
        search.found(["acme-review", "inbox", "globex-review"])
        try await searchFinished(fixture)

        XCTAssertEqual(move.destinationGroups.map(\.heading), [nil])
        let destinations = move.destinationGroups.flatMap(\.destinations)
        XCTAssertEqual(destinations.map(\.id), ["acme-review", "inbox", "globex-review"])
        XCTAssertEqual(destinations.map(\.name), ["Code review", "Inbox", "Code review"])
        XCTAssertEqual(destinations.map(\.projectName), ["Acme", nil, "Globex"])
        XCTAssertEqual(move.selectedTaskID, "acme-review")
    }

    @MainActor
    func testSelectionUsesWorkerRankingAndClampsKeyboardNavigation() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        _ = try await open(fixture, candidates: [thirdTask, secondTask])
        let move = fixture.worklogMove
        XCTAssertEqual(move.destinationGroups.taskIDs, [thirdTask.id, secondTask.id])
        XCTAssertEqual(move.destinationGroups.map(\.heading), [nil], "Without projects, the list has no headings.")
        XCTAssertEqual(move.selectedTaskID, thirdTask.id)
        move.moveSelection(by: 1)
        XCTAssertEqual(move.selectedTaskID, secondTask.id)
        move.moveSelection(by: 100)
        XCTAssertEqual(move.selectedTaskID, secondTask.id)
        move.moveSelection(by: -100)
        XCTAssertEqual(move.selectedTaskID, thirdTask.id)
        move.select(taskID: "missing")
        XCTAssertEqual(move.selectedTaskID, thirdTask.id)
    }

    @MainActor
    func testCandidateResponseThatArrivesDuringSleepIsAccepted() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        _ = try await open(fixture)
        fixture.worklogMove.setQuery("Destination")
        let search = try await fixture.client.next()
        fixture.sync.sleep()
        try await loadCandidates(fixture, search)

        XCTAssertFalse(fixture.worklogMove.isSearching)
        XCTAssertEqual(fixture.worklogMove.selectedTaskID, secondTask.id)
        XCTAssertEqual(searches(fixture), 2)
    }

    @MainActor
    func testHistoryReloadDoesNotChangeTheOpenMover() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        let log = try await open(fixture)
        fixture.features.worklogHistory.reload()
        let history = try await fixture.client.next()
        let changed = WorklogItem(
            id: log.id, taskId: log.taskId, start: log.start, end: "2024-12-30T10:30:00.000000Z")
        history.succeed(HistoryPage(worklogs: [changed], nextCursor: nil, reset: false))
        try await fixture.settled()

        XCTAssertEqual(fixture.features.worklogHistory.worklogs, [changed])
        XCTAssertEqual(fixture.worklogMove.original, log)
        XCTAssertNil(fixture.worklogMove.error)
        XCTAssertTrue(fixture.worklogMove.canSubmit)
    }

    @MainActor
    func testRemoteMoveReceiptAcceptsNewerTrackingAndDestinationMetadata() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        let log = try await open(fixture, worklog: activeWorklog)
        fixture.worklogMove.submit()
        let command = try await fixture.client.next()
        let moved = WorklogItem(id: log.id, taskId: secondTask.id, start: log.start, end: nil)
        let archived = TaskItem(id: secondTask.id, name: secondTask.name, archived: true, latestStart: nil)
        command.moved(
            worklog: moved,
            resources: TaskListResources(tasks: [firstTask, archived], active: nil))
        try await fixture.waitUntil("the reloaded task list") { fixture.features.tracking.active == nil }
        XCTAssertNil(fixture.features.tracking.active)
        XCTAssertEqual(fixture.features.taskCatalog.tasks, [firstTask, archived])
        XCTAssertNil(fixture.worklogMove.error)
        XCTAssertFalse(fixture.worklogMove.isPresented)
    }

    @MainActor
    func testCommittedMoveSurvivesFailedResourceRefresh() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        let log = try await open(fixture, worklog: activeWorklog)
        fixture.worklogMove.submit()
        let command = try await fixture.client.next()
        let moved = WorklogItem(id: log.id, taskId: secondTask.id, start: log.start, end: nil)
        command.moved(worklog: moved)
        let refresh = try await fixture.client.next()
        XCTAssertEqual(refresh.operation, .refresh(fixture.features.connection.settings))
        refresh.fail(BridgeFailure(message: "Server unavailable", kind: "unavailable"))
        try await finishHistory(fixture)

        XCTAssertEqual(fixture.features.tracking.active, log)
        XCTAssertFalse(fixture.worklogMove.isPresented)
        XCTAssertNil(fixture.worklogMove.error)
        XCTAssertTrue(fixture.features.connection.stale)
        XCTAssertEqual(moves(fixture), 1)
    }

    @MainActor
    func testSuccessfulMovePreservesUnrelatedSelectedHistoryWhenReloadFails() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        let log = try await open(fixture)
        let tasks = [firstTask, secondTask, thirdTask]
        fixture.sync.refresh()
        let refresh = try await fixture.client.next()
        refresh.succeed(TaskListResources(tasks: tasks, active: nil))
        try await fixture.settled()
        fixture.features.navigation.showTask(id: thirdTask.id)
        let selectedHistory = try await fixture.client.next()
        let unrelated = WorklogItem(id: "unrelated", taskId: thirdTask.id, start: log.start, end: log.end)
        selectedHistory.succeed(HistoryPage(worklogs: [unrelated], nextCursor: "older-third", reset: false))
        try await fixture.settled()
        fixture.worklogMove.submit()
        let command = try await fixture.client.next()
        XCTAssertEqual(command.operation, .move(expected: log, destination: secondTask.id))
        let moved = WorklogItem(id: log.id, taskId: secondTask.id, start: log.start, end: log.end)
        command.moved(worklog: moved, resources: TaskListResources(tasks: tasks, active: nil))
        let history = try await fixture.client.next()
        XCTAssertEqual(history.operation, .history(task: thirdTask.id, cursor: nil))
        XCTAssertEqual(fixture.features.worklogHistory.worklogs, [unrelated])
        XCTAssertEqual(fixture.features.worklogHistory.nextCursor, "older-third")
        history.fail(BridgeFailure(message: "History unavailable"))
        try await fixture.settled()
        XCTAssertEqual(fixture.features.taskCatalog.selectedTaskID, thirdTask.id)
        XCTAssertEqual(fixture.features.worklogHistory.worklogs, [unrelated])
    }

    @MainActor
    func testCancelledOpeningIgnoresLateCandidatesAndReopenedSheetSearchesAgain() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        try await fixture.start(TaskListResources(tasks: [firstTask, secondTask], active: activeWorklog))
        fixture.worklogMove.open(worklog: activeWorklog)
        let opening = try await fixture.client.next()
        fixture.worklogMove.cancel()
        opening.found([secondTask.id])
        try await fixture.replyHandled()
        XCTAssertFalse(fixture.worklogMove.isPresented)
        XCTAssertEqual(fixture.worklogMove.destinationGroups.taskIDs, [])
        fixture.worklogMove.open(worklog: activeWorklog)
        let search = try await fixture.client.next()
        XCTAssertEqual(search.operation, .candidates(source: firstTask.id, query: ""))
        try await loadCandidates(fixture, search)
        XCTAssertTrue(fixture.worklogMove.canSubmit)
    }

    @MainActor
    func testReplyFromAnEarlierOpeningIsDroppedWhileTheReopenedSearchRuns() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        try await fixture.start(TaskListResources(tasks: [firstTask, secondTask], active: activeWorklog))
        fixture.worklogMove.open(worklog: activeWorklog)
        let first = try await fixture.client.next()
        fixture.worklogMove.cancel()
        fixture.worklogMove.open(worklog: activeWorklog)
        let second = try await fixture.client.next()

        first.found([thirdTask.id])
        try await fixture.replyHandled()

        XCTAssertTrue(fixture.worklogMove.isSearching)
        XCTAssertEqual(fixture.worklogMove.destinationGroups.taskIDs, [])
        try await loadCandidates(fixture, second)
        XCTAssertEqual(fixture.worklogMove.destinationGroups.taskIDs, [secondTask.id])
        XCTAssertEqual(fixture.worklogMove.selectedTaskID, secondTask.id)
    }

    @MainActor
    func testCancelledOpeningIgnoresALateSearchFailure() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        try await fixture.start(TaskListResources(tasks: [firstTask, secondTask], active: activeWorklog))
        fixture.worklogMove.open(worklog: activeWorklog)
        let opening = try await fixture.client.next()
        fixture.worklogMove.cancel()
        opening.fail(BridgeFailure(message: "Late failure"))
        try await fixture.replyHandled()
        XCTAssertFalse(fixture.worklogMove.isPresented)
        XCTAssertNil(fixture.worklogMove.error)
    }

    @MainActor
    func testMoveIsSentWhileAPollRunsAndTrackingStaysUsable() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        let log = try await open(fixture, worklog: activeWorklog)
        let running = TaskListResources(tasks: [firstTask, secondTask], active: log)
        fixture.sync.refresh()
        let poll = try await fixture.client.next()
        fixture.worklogMove.submit()
        let command = try await fixture.client.next()
        XCTAssertEqual(command.operation, .move(expected: log, destination: secondTask.id))
        XCTAssertEqual(fixture.client.maximumOutstandingRequests, 2)
        fixture.worklogMove.select(taskID: "ignored")
        fixture.worklogMove.setQuery("ignored")
        XCTAssertEqual(fixture.worklogMove.selectedTaskID, secondTask.id)
        XCTAssertEqual(fixture.worklogMove.query, "")
        XCTAssertTrue(fixture.trackingAvailability.canStop)
        try await fixture.update("the poll result") { poll.succeed(running) }
        XCTAssertTrue(fixture.worklogMove.isSubmitting)
        let moved = WorklogItem(id: log.id, taskId: secondTask.id, start: log.start, end: nil)
        command.moved(worklog: moved, resources: TaskListResources(tasks: [firstTask, secondTask], active: moved))
        try await finishHistory(fixture)
        XCTAssertEqual(fixture.features.tracking.active, moved)
        XCTAssertFalse(fixture.worklogMove.isPresented)
    }

    @MainActor
    func testSuccessfulMoveKeepsTheContentDuringDismissal() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        let log = try await open(fixture, worklog: activeWorklog)
        fixture.worklogMove.submit()
        let command = try await fixture.client.next()
        XCTAssertTrue(fixture.worklogMove.isSubmitting)
        let moved = WorklogItem(id: log.id, taskId: secondTask.id, start: log.start, end: nil)
        command.moved(worklog: moved, resources: TaskListResources(tasks: [firstTask, secondTask], active: moved))
        let history = try await fixture.client.next()
        XCTAssertFalse(fixture.worklogMove.isPresented)
        XCTAssertFalse(fixture.worklogMove.isSubmitting)
        history.succeed(emptyPage)
        try await fixture.settled()
        XCTAssertEqual(fixture.worklogMove.original, log)
        XCTAssertEqual(fixture.worklogMove.sourceTitle, firstTask.name)
        XCTAssertEqual(fixture.worklogMove.destinationGroups.taskIDs, [secondTask.id])
        XCTAssertEqual(fixture.worklogMove.selectedTaskID, secondTask.id)
        XCTAssertFalse(fixture.worklogMove.canSubmit)
    }

    @MainActor
    func testKeyboardSelectionMovesFromTheSelectedCandidateAndStopsAtTheBounds() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        let candidates = [secondTask, thirdTask, fourthTask]
        _ = try await open(fixture, candidates: candidates)
        let move = fixture.worklogMove
        move.select(taskID: candidates[1].id)

        move.moveSelection(by: 1)
        XCTAssertEqual(move.selectedTaskID, candidates[2].id)
        move.moveSelection(by: 1)
        XCTAssertEqual(move.selectedTaskID, candidates[2].id)
        move.moveSelection(by: -1)
        XCTAssertEqual(move.selectedTaskID, candidates[1].id)
        move.moveSelection(by: -2)
        XCTAssertEqual(move.selectedTaskID, candidates[0].id)
        move.moveSelection(by: -1)
        XCTAssertEqual(move.selectedTaskID, candidates[0].id)
    }

    @MainActor
    func testExactTimestampComparisonKeepsMicrosecondsAndEquivalentOffsets() async {
        XCTAssertTrue(sameWorklogTimestamp("2024-12-30T09:00:12.123456Z", "2024-12-30T10:00:12.123456000+01:00"))
        XCTAssertFalse(sameWorklogTimestamp("2024-12-30T09:00:12.123456Z", "2024-12-30T09:00:12.123457Z"))
        XCTAssertTrue(sameWorklogTimestamp("2024-12-30T09:00:12Z", "2024-12-30T09:00:12.000Z"))
        XCTAssertFalse(sameWorklogTimestamp("invalid", "also invalid"))
        XCTAssertFalse(sameWorklogTimestamp("2024-12-30T09:00:12.Z", "2024-12-30T09:00:12.000Z"))
        XCTAssertFalse(sameWorklogTimestamp("2024-12-30T09:00:12.1234567890Z", "2024-12-30T09:00:12.000Z"))
        XCTAssertFalse(sameWorklogTimestamp(nil, "2024-12-30T09:00:12.000Z"))
    }
}
