import XCTest
@testable import TrackerClient

final class QuickTrackStoreTests: XCTestCase {
    /// Starts the fixture with the window shown, so opening the dialog sends only its search.
    @MainActor
    private func started(_ resources: TaskListResources) async throws -> Fixture {
        let fixture = Fixture()
        fixture.sync.setWindowVisible(true)
        try await fixture.start(resources)
        return fixture
    }

    /// Opens the dialog and answers its first search.
    @MainActor
    private func open(_ fixture: Fixture, results: [String]) async throws {
        let store = fixture.features.quickTrack
        store.open()
        XCTAssertTrue(store.isPresented)
        try await answer(fixture, query: "", with: results)
    }

    @MainActor
    private func answer(_ fixture: Fixture, query: String, with results: [String]) async throws {
        let search = try await fixture.client.next()
        XCTAssertEqual(search.operation, .search(query: query))
        try await fixture.update("the search result") {
            search.found(results)
        } until: {
            !fixture.features.quickTrack.isSearching
        }
    }

    @MainActor
    func testOpeningSearchesWithAnEmptyQueryAndListsTheResult() async throws {
        let fixture = try await started(TaskListResources(tasks: [firstTask, secondTask], active: nil))
        defer { fixture.cleanup() }
        let store = fixture.features.quickTrack
        try await open(fixture, results: [secondTask.id, firstTask.id])
        XCTAssertEqual(store.content.tasks.map(\.id), [secondTask.id, firstTask.id])
        XCTAssertNil(store.content.highlight)
        XCTAssertEqual(store.query, "")
    }

    @MainActor
    func testWithoutASearchTextAllTasksShowWhileTheSearchRuns() async throws {
        let fixture = try await started(TaskListResources(tasks: [firstTask, secondTask], active: nil))
        defer { fixture.cleanup() }
        let store = fixture.features.quickTrack
        store.open()
        XCTAssertEqual(Set(store.content.tasks.map(\.id)), [firstTask.id, secondTask.id], "Nothing answered yet.")
        for ranked in [[secondTask.id, firstTask.id], [firstTask.id, secondTask.id]] {
            try await answer(fixture, query: "", with: ranked)
            store.setQuery("sec")
            try await answer(fixture, query: "sec", with: [secondTask.id])
            store.cancel()
            XCTAssertTrue(store.isSearching)
            XCTAssertEqual(store.content.tasks.map(\.id), ranked, "Escape clears the search.")
        }
        store.close()
        store.open()
        XCTAssertEqual(store.content.tasks.map(\.id), [firstTask.id, secondTask.id], "The dialog opens again.")
    }

    @MainActor
    func testHeaderNamesTheRunningTaskFromTheStores() async throws {
        let fixture = try await started(TaskListResources(tasks: [firstTask, secondTask], active: activeWorklog))
        defer { fixture.cleanup() }
        let store = fixture.features.quickTrack
        try await open(fixture, results: [secondTask.id])
        XCTAssertEqual(store.content.header.title, firstTask.name)
        XCTAssertEqual(store.content.header.taskID, firstTask.id)
    }

    @MainActor
    func testOpeningCountsAsVisibleUIForTheSync() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        try await fixture.start(TaskListResources(tasks: [firstTask], active: nil))
        let store = fixture.features.quickTrack
        store.open()
        let operations = [try await fixture.client.next(), try await fixture.client.next()].map(\.operation)
        XCTAssertTrue(operations.contains(.search(query: "")))
        XCTAssertTrue(operations.contains(.refresh(.local)), "Showing the dialog refreshes like the window does.")
        store.open()
        XCTAssertEqual(fixture.client.operations.count { $0 == .search(query: "") }, 1, "A second open is ignored.")
    }

    @MainActor
    func testTypingSearchesTheTrimmedQueryAndDropsOlderResults() async throws {
        let fixture = try await started(TaskListResources(tasks: [firstTask, secondTask], active: nil))
        defer { fixture.cleanup() }
        let store = fixture.features.quickTrack
        try await open(fixture, results: [firstTask.id, secondTask.id])
        store.setQuery(" fir")
        let older = try await fixture.client.next()
        XCTAssertEqual(older.operation, .search(query: "fir"))
        store.setQuery(" sec ")
        store.setQuery(" sec ")
        let newer = try await fixture.client.next()
        XCTAssertEqual(newer.operation, .search(query: "sec"))
        older.found([firstTask.id])
        try await fixture.replyHandled()
        XCTAssertTrue(store.isSearching)
        XCTAssertEqual(store.content.tasks.map(\.id), [firstTask.id, secondTask.id])
        try await fixture.update("the newer result") {
            newer.found([secondTask.id])
        } until: {
            !store.isSearching
        }
        XCTAssertEqual(store.content.tasks.map(\.id), [secondTask.id])
        XCTAssertEqual(store.content.highlight, .task(secondTask.id))
        XCTAssertEqual(fixture.client.operations.count { $0 == .search(query: "sec") }, 1)
    }

    /// Loads `tasks` like a poll does.
    @MainActor
    private func reload(_ fixture: Fixture, tasks: [TaskItem], active: WorklogItem? = nil) async throws {
        fixture.sync.refresh()
        let refresh = try await fixture.client.next()
        refresh.succeed(TaskListResources(tasks: tasks, active: active))
        try await fixture.replyHandled()
    }

    @MainActor
    func testASearchOfAChangedListDoesNotPreselectCreateWhileTheRunningTaskMatches() async throws {
        let fixture = try await started(TaskListResources(tasks: [secondTask], active: nil))
        defer { fixture.cleanup() }
        let store = fixture.features.quickTrack
        try await open(fixture, results: [secondTask.id])
        store.setQuery("fir")
        try await answer(fixture, query: "fir", with: [])
        XCTAssertEqual(store.content.highlight, .create)
        // Another client creates the first task and starts it.
        try await reload(fixture, tasks: [firstTask, secondTask], active: activeWorklog)
        try await answer(fixture, query: "fir", with: [firstTask.id])
        XCTAssertNil(store.content.highlight)
        try await reload(fixture, tasks: [firstTask], active: activeWorklog)
        let search = try await fixture.client.next()
        try await fixture.update("the failed search") {
            search.fail(BridgeFailure(message: "offline"))
        } until: {
            store.searchError != nil
        }
        XCTAssertNil(store.content.highlight, "A failed search doesn't tell whether a task matches.")
    }

    @MainActor
    func testAChangedTaskListSearchesAgainAndKeepsTheChosenHighlight() async throws {
        let fixture = try await started(TaskListResources(tasks: [firstTask], active: nil))
        defer { fixture.cleanup() }
        let store = fixture.features.quickTrack
        try await open(fixture, results: [firstTask.id])
        store.setQuery("s")
        try await answer(fixture, query: "s", with: [firstTask.id])
        store.moveHighlight(down: true)
        XCTAssertEqual(store.content.highlight, .create)
        try await reload(fixture, tasks: [firstTask, secondTask])
        try await answer(fixture, query: "s", with: [secondTask.id, firstTask.id])
        XCTAssertEqual(store.content.tasks.map(\.id), [secondTask.id, firstTask.id])
        XCTAssertEqual(store.content.highlight, .create)
        try await reload(fixture, tasks: [firstTask, secondTask])
        try await reload(fixture, tasks: [secondTask])
        try await answer(fixture, query: "s", with: [secondTask.id])
        XCTAssertEqual(
            fixture.client.operations.count { $0 == .search(query: "s") }, 3, "An unchanged list needs no search.")
    }

    @MainActor
    func testOnlyAChosenRowKeepsTheHighlightWhenTheRunningTaskGetsTheTypedName() async throws {
        // Another project has a task with the same name.
        let twin = TaskItem(id: "task-twin", name: firstTask.name, archived: false, latestStart: nil)
        let tasks = [firstTask, secondTask, twin]
        let fixture = try await started(TaskListResources(tasks: tasks, active: nil))
        defer { fixture.cleanup() }
        let store = fixture.features.quickTrack
        try await open(fixture, results: tasks.map(\.id))
        store.setQuery("first task")
        try await answer(fixture, query: "first task", with: [twin.id, firstTask.id])
        XCTAssertEqual(store.content.highlight, .task(twin.id))
        // Another client starts the first task.
        try await reload(fixture, tasks: tasks, active: activeWorklog)
        XCTAssertNil(store.content.highlight, "The user didn't choose the highlighted row.")
        let history = try await fixture.client.next()
        XCTAssertEqual(history.operation, .history(task: firstTask.id, cursor: nil))
        history.succeed(emptyPage)
        store.moveHighlight(down: true)
        XCTAssertEqual(store.content.highlight, .task(twin.id))
        try await reload(fixture, tasks: [firstTask, twin], active: activeWorklog)
        try await answer(fixture, query: "first task", with: [firstTask.id, twin.id])
        XCTAssertEqual(store.content.highlight, .task(twin.id), "The user chose this row.")
    }

    @MainActor
    func testAChosenRowThatDisappearedDoesNotTakeTheHighlightBack() async throws {
        let third = TaskItem(id: "task-three", name: "Third task", archived: false, latestStart: nil)
        let fixture = try await started(TaskListResources(tasks: [firstTask, secondTask, third], active: nil))
        defer { fixture.cleanup() }
        let store = fixture.features.quickTrack
        try await open(fixture, results: [])
        store.setQuery("t")
        try await answer(fixture, query: "t", with: [firstTask.id, secondTask.id, third.id])
        store.moveHighlight(down: true)
        XCTAssertEqual(store.content.highlight, .task(secondTask.id))
        try await reload(fixture, tasks: [firstTask, third])
        try await answer(fixture, query: "t", with: [firstTask.id, third.id])
        XCTAssertEqual(store.content.highlight, .task(firstTask.id))
        try await reload(fixture, tasks: [firstTask, secondTask, third])
        try await answer(fixture, query: "t", with: [secondTask.id, firstTask.id, third.id])
        XCTAssertEqual(store.content.highlight, .task(firstTask.id), "Return starts the row that the user saw.")
        store.setQuery("ta")
        try await answer(fixture, query: "ta", with: [secondTask.id, firstTask.id])
        XCTAssertEqual(store.content.highlight, .task(secondTask.id), "Typing highlights the first match again.")
    }

    @MainActor
    func testReturnDuringTheSearchOfAChangedListStartsTheTaskThatWasHighlighted() async throws {
        let fixture = try await started(TaskListResources(tasks: [firstTask], active: nil))
        defer { fixture.cleanup() }
        let store = fixture.features.quickTrack
        try await open(fixture, results: [firstTask.id])
        store.setQuery("s")
        // The search may know the new task before the task list does.
        try await answer(fixture, query: "s", with: [secondTask.id, firstTask.id])
        try await reload(fixture, tasks: [firstTask, secondTask])
        let search = try await fixture.client.next()
        store.activate()
        search.found([secondTask.id, firstTask.id])
        let start = try await fixture.client.next()
        guard case .start(let task, _, _) = start.operation else {
            return XCTFail("Expected a start request, got \(start.operation)")
        }
        XCTAssertEqual(task, firstTask.id, "The new match ranks first, but the user saw the other one highlighted.")
    }

    @MainActor
    func testReturnStartsTheHighlightedTaskAndCloses() async throws {
        let fixture = try await started(TaskListResources(tasks: [firstTask, secondTask], active: activeWorklog))
        defer { fixture.cleanup() }
        let store = fixture.features.quickTrack
        try await open(fixture, results: [firstTask.id, secondTask.id])
        store.moveHighlight(down: true)
        XCTAssertEqual(store.content.highlight, .task(secondTask.id))
        store.activate()
        let start = try await fixture.client.next()
        guard case .start(let task, let expected, _) = start.operation else {
            return XCTFail("Expected a start request, got \(start.operation)")
        }
        XCTAssertEqual(task, secondTask.id)
        XCTAssertEqual(expected, activeWorklog.id)
        XCTAssertTrue(store.isPresented, "The dialog waits, so it can show a failure.")
        try await fixture.update("the accepted request") {
            start.succeed(TaskListResources(tasks: [firstTask, secondTask], active: activeWorklog))
        } until: {
            !store.isPresented
        }
    }

    @MainActor
    func testReturnOnTheHeaderStopsTrackingAndCloses() async throws {
        let fixture = try await started(TaskListResources(tasks: [firstTask, secondTask], active: activeWorklog))
        defer { fixture.cleanup() }
        let store = fixture.features.quickTrack
        try await open(fixture, results: [secondTask.id])
        store.moveHighlight(down: false)
        XCTAssertEqual(store.content.highlight, .header)
        store.activate()
        let stop = try await fixture.client.next()
        guard case .stop(let worklog, _) = stop.operation else {
            return XCTFail("Expected a stop request, got \(stop.operation)")
        }
        XCTAssertEqual(worklog, activeWorklog.id)
        try await fixture.update("the accepted request") {
            stop.succeed(TaskListResources(tasks: [firstTask, secondTask], active: activeWorklog))
        } until: {
            !store.isPresented
        }
    }

    @MainActor
    func testAFailedStartKeepsTheDialogOpenWithTheErrorUntilItCloses() async throws {
        let resources = TaskListResources(tasks: [firstTask, secondTask], active: nil)
        let fixture = try await started(resources)
        defer { fixture.cleanup() }
        let store = fixture.features.quickTrack
        let tracking = fixture.features.tracking
        tracking.setTrackerWindowOpen(true)
        try await open(fixture, results: [firstTask.id, secondTask.id])
        store.activate(.task(secondTask.id))
        let start = try await fixture.client.next()
        start.fail(BridgeFailure(message: "Start rejected"))
        let reload = try await fixture.client.next()
        try await fixture.update("the reload") {
            reload.succeed(resources)
        } until: {
            !tracking.isSubmitting
        }
        XCTAssertTrue(store.isPresented)
        XCTAssertEqual(store.content.statusLines, ["Start rejected"])
        XCTAssertEqual(store.content.highlight, .task(secondTask.id), "Return can try again.")
        XCTAssertFalse(tracking.showsAlert, "The alert would take the focus and close the dialog.")
        XCTAssertTrue(fixture.features.presentationGate.canPresent)
        store.close()
        XCTAssertNil(tracking.error, "The user saw the error in the dialog.")
    }

    @MainActor
    func testAFailureAfterTheDialogClosedShowsInTheTrackerWindow() async throws {
        let resources = TaskListResources(tasks: [firstTask, secondTask], active: nil)
        let fixture = try await started(resources)
        defer { fixture.cleanup() }
        let store = fixture.features.quickTrack
        let tracking = fixture.features.tracking
        tracking.setTrackerWindowOpen(true)
        try await open(fixture, results: [firstTask.id, secondTask.id])
        store.activate(.task(secondTask.id))
        let start = try await fixture.client.next()
        start.fail(BridgeFailure(message: "Start rejected"))
        let reload = try await fixture.client.next()
        store.close()
        try await fixture.update("the reload") {
            reload.succeed(resources)
        } until: {
            !tracking.isSubmitting
        }
        XCTAssertEqual(tracking.error, "Start rejected")
        XCTAssertTrue(tracking.showsAlert)
    }

    @MainActor
    func testAnAcceptedStartLeavesALaterOpeningAlone() async throws {
        let resources = TaskListResources(tasks: [firstTask, secondTask], active: nil)
        let fixture = try await started(resources)
        defer { fixture.cleanup() }
        let store = fixture.features.quickTrack
        try await open(fixture, results: [firstTask.id, secondTask.id])
        store.activate(.task(secondTask.id))
        let start = try await fixture.client.next()
        store.close()
        try await open(fixture, results: [firstTask.id, secondTask.id])
        try await fixture.update("the accepted request and its reload") {
            start.succeed(resources)
        } until: {
            !fixture.features.tracking.isSubmitting
        }
        XCTAssertTrue(store.isPresented)
    }

    @MainActor
    func testReturnOnTheCreateRowWhileARequestRunsIsRejected() async throws {
        let fixture = try await started(TaskListResources(tasks: [firstTask], active: nil))
        defer { fixture.cleanup() }
        let store = fixture.features.quickTrack
        var rejections = 0
        store.onReject = { rejections += 1 }
        try await open(fixture, results: [firstTask.id])
        store.setQuery("Brand new")
        try await answer(fixture, query: "Brand new", with: [])
        fixture.features.tracking.beginSubmitting()
        store.activate()
        XCTAssertEqual(rejections, 1, "The new task couldn't start while another request runs.")
        XCTAssertFalse(store.isCreating)
    }

    @MainActor
    func testReturnWithoutAnActionableHighlightRejectsAndStaysOpen() async throws {
        let fixture = try await started(TaskListResources(tasks: [firstTask, secondTask], active: nil))
        defer { fixture.cleanup() }
        let store = fixture.features.quickTrack
        var rejections = 0
        store.onReject = { rejections += 1 }
        try await open(fixture, results: [firstTask.id])
        store.activate()
        XCTAssertEqual(rejections, 1, "Nothing is highlighted with an empty query.")
        store.highlight(.header)
        store.activate()
        XCTAssertEqual(rejections, 2, "The header can't stop anything while idle.")
        store.highlight(.task(firstTask.id))
        fixture.features.tracking.beginSubmitting()
        store.activate()
        XCTAssertEqual(rejections, 3, "A task can't start while another request runs.")
        fixture.features.tracking.endSubmitting()
        XCTAssertTrue(store.isPresented)
        XCTAssertFalse(fixture.client.operations.contains { if case .start = $0 { true } else { false } })
    }

    @MainActor
    func testReturnWhileSearchingActsOnTheNewResult() async throws {
        let fixture = try await started(TaskListResources(tasks: [firstTask, secondTask], active: nil))
        defer { fixture.cleanup() }
        let store = fixture.features.quickTrack
        try await open(fixture, results: [firstTask.id, secondTask.id])
        store.setQuery("sec")
        let search = try await fixture.client.next()
        store.activate()
        XCTAssertTrue(store.isPresented, "Return waits for the current query's result.")
        search.found([secondTask.id])
        let start = try await fixture.client.next()
        guard case .start(let task, _, _) = start.operation else {
            return XCTFail("Expected a start request, got \(start.operation)")
        }
        XCTAssertEqual(task, secondTask.id)
    }

    @MainActor
    func testTypingAgainCancelsAPendingReturn() async throws {
        let fixture = try await started(TaskListResources(tasks: [firstTask, secondTask], active: nil))
        defer { fixture.cleanup() }
        let store = fixture.features.quickTrack
        try await open(fixture, results: [firstTask.id, secondTask.id])
        store.setQuery("s")
        let first = try await fixture.client.next()
        store.activate()
        store.setQuery("se")
        let second = try await fixture.client.next()
        first.found([secondTask.id])
        try await fixture.update("the newer result") {
            second.found([secondTask.id])
        } until: {
            !store.isSearching
        }
        XCTAssertTrue(store.isPresented)
        XCTAssertFalse(fixture.client.operations.contains { if case .start = $0 { true } else { false } })
    }

    @MainActor
    func testEscapeClearsTheQueryThenCloses() async throws {
        let fixture = try await started(TaskListResources(tasks: [firstTask], active: nil))
        defer { fixture.cleanup() }
        let store = fixture.features.quickTrack
        try await open(fixture, results: [firstTask.id])
        store.setQuery("fir")
        try await answer(fixture, query: "fir", with: [firstTask.id])
        store.cancel()
        XCTAssertEqual(store.query, "")
        XCTAssertTrue(store.isPresented)
        try await answer(fixture, query: "", with: [firstTask.id])
        store.cancel()
        XCTAssertFalse(store.isPresented)
    }

    @MainActor
    func testClosingDropsALateResultAndReopeningStartsFresh() async throws {
        let fixture = try await started(TaskListResources(tasks: [firstTask, secondTask], active: nil))
        defer { fixture.cleanup() }
        let store = fixture.features.quickTrack
        try await open(fixture, results: [firstTask.id, secondTask.id])
        store.moveHighlight(down: true)
        store.setQuery("sec")
        let late = try await fixture.client.next()
        store.close()
        XCTAssertFalse(store.isSearching)
        late.found([secondTask.id])
        try await fixture.replyHandled()
        XCTAssertEqual(store.results, [firstTask.id, secondTask.id], "A result after closing is dropped.")
        store.setQuery("ignored")
        store.moveHighlight(down: true)
        store.highlight(.header)
        store.activate()
        XCTAssertEqual(store.query, "sec", "A closed dialog ignores input.")
        try await open(fixture, results: [secondTask.id])
        XCTAssertEqual(store.query, "")
        XCTAssertNil(store.content.highlight)
    }

    @MainActor
    func testFailedSearchShowsTheErrorAndAnEmptyList() async throws {
        let fixture = try await started(TaskListResources(tasks: [firstTask], active: nil))
        defer { fixture.cleanup() }
        let store = fixture.features.quickTrack
        store.open()
        let search = try await fixture.client.next()
        try await fixture.update("the failed search") {
            search.fail(BridgeFailure(message: "offline"))
        } until: {
            !store.isSearching
        }
        XCTAssertEqual(store.content.tasks, [])
        XCTAssertEqual(store.content.statusLines, ["Search failed: offline"])
        store.setQuery("f")
        try await answer(fixture, query: "f", with: [firstTask.id])
        XCTAssertEqual(store.content.statusLines, [])
    }

    @MainActor
    func testClickingARowDuringASearchStartsThatRow() async throws {
        let fixture = try await started(TaskListResources(tasks: [firstTask, secondTask], active: nil))
        defer { fixture.cleanup() }
        let store = fixture.features.quickTrack
        try await open(fixture, results: [firstTask.id, secondTask.id])
        store.setQuery("sec")
        _ = try await fixture.client.next()
        store.activate(.task(firstTask.id))
        let start = try await fixture.client.next()
        guard case .start(let task, _, _) = start.operation else {
            return XCTFail("Expected a start request, got \(start.operation)")
        }
        XCTAssertEqual(task, firstTask.id, "The click acts on its row, not on the next search's first match.")
    }

    @MainActor
    func testPendingReturnDoesNotRunAfterAFailedSearch() async throws {
        let fixture = try await started(TaskListResources(tasks: [firstTask], active: nil))
        defer { fixture.cleanup() }
        let store = fixture.features.quickTrack
        var rejections = 0
        store.onReject = { rejections += 1 }
        try await open(fixture, results: [firstTask.id])
        store.setQuery("Brand new")
        let search = try await fixture.client.next()
        store.activate()
        try await fixture.update("the failed search") {
            search.fail(BridgeFailure(message: "offline"))
        } until: {
            !store.isSearching
        }
        XCTAssertTrue(store.isPresented)
        XCTAssertEqual(rejections, 0)
        XCTAssertFalse(fixture.client.operations.contains { if case .create = $0 { true } else { false } })
    }

    @MainActor
    func testClickOnARowANewerSearchRemovedIsRejected() async throws {
        let fixture = try await started(TaskListResources(tasks: [firstTask, secondTask], active: nil))
        defer { fixture.cleanup() }
        let store = fixture.features.quickTrack
        var rejections = 0
        store.onReject = { rejections += 1 }
        try await open(fixture, results: [firstTask.id, secondTask.id])
        store.setQuery("sec")
        try await answer(fixture, query: "sec", with: [secondTask.id])
        store.activate(.task(firstTask.id))
        XCTAssertEqual(rejections, 1)
        XCTAssertTrue(store.isPresented)
        XCTAssertEqual(store.content.highlight, .task(secondTask.id))
        XCTAssertFalse(fixture.client.operations.contains { if case .start = $0 { true } else { false } })
    }
}
