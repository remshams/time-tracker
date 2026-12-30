import Foundation
import XCTest
@testable import TrackerClient

/// The fake clock starts at 2025-01-01T00:00:00Z, exactly on a minute.
final class WorklogSplitTests: XCTestCase {
    private let precise = WorklogItem(
        id: "precise", taskId: firstTask.id,
        start: "2024-12-30T09:00:12.123456Z", end: "2024-12-30T10:00:45.654321Z")
    private let running = WorklogItem(id: "running", taskId: firstTask.id, start: "2024-12-31T23:30:00.000Z", end: nil)
    private let resources = TaskListResources(tasks: [firstTask, secondTask], active: nil)

    @MainActor
    private func date(_ value: String) -> Date {
        guard let date = parseTimestamp(value) else {
            XCTFail("Invalid test timestamp \(value)")
            return .distantPast
        }
        return date
    }

    private func completed(_ start: String, _ end: String) -> WorklogItem {
        WorklogItem(id: "completed", taskId: firstTask.id, start: start, end: end)
    }

    /// Shows `worklog` in the history, or as the running worklog, and opens the split dialog for it.
    @MainActor
    private func open(_ fixture: Fixture, worklog: WorklogItem? = nil) async throws -> WorklogItem {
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
        fixture.worklogSplit.open(worklog: log)
        XCTAssertTrue(fixture.worklogSplit.isPresented)
        return log
    }

    /// Turns the move on, answers its search and waits until the store shows the result.
    @MainActor
    private func enableMove(_ fixture: Fixture, candidates: [TaskItem]? = nil) async throws {
        fixture.worklogSplit.setMovesHalf(true)
        let search = try await fixture.client.next()
        XCTAssertEqual(search.operation, .candidates(source: firstTask.id, query: fixture.worklogSplit.query))
        try await loadCandidates(fixture, search, candidates)
    }

    @MainActor
    private func loadCandidates(
        _ fixture: Fixture, _ request: FakeClient.Request, _ values: [TaskItem]? = nil
    ) async throws {
        request.found((values ?? [secondTask]).map(\.id))
        try await searchFinished(fixture)
    }

    @MainActor
    private func searchFinished(_ fixture: Fixture) async throws {
        try await fixture.waitUntil("the search result") { !fixture.worklogSplit.isSearching }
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

    /// Submits, fails the request and answers the reload that follows.
    @MainActor
    private func rejectSplit(_ fixture: Fixture, with failure: BridgeFailure, log: WorklogItem) async throws {
        fixture.worklogSplit.submit()
        let command = try await fixture.client.next()
        command.fail(failure)
        let reload = try await fixture.client.next()
        XCTAssertEqual(reload.operation, .refresh(fixture.features.connection.settings))
        reload.succeed(TaskListResources(tasks: [firstTask, secondTask], active: log.end == nil ? log : nil))
        try await finishHistory(fixture, rows: log.end == nil ? [] : [log])
    }

    private func halves(of log: WorklogItem, at split: String, laterTask: String? = nil) -> WorklogSplitResult {
        WorklogSplitResult(
            earlier: WorklogItem(id: log.id, taskId: log.taskId, start: log.start, end: split),
            later: WorklogItem(id: "later", taskId: laterTask ?? log.taskId, start: split, end: log.end))
    }

    @MainActor
    private func splits(_ fixture: Fixture) -> Int {
        fixture.client.operations.filter {
            if case .split = $0 { return true }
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
    private static func read(_ store: WorklogSplitStore) {
        _ = store.isPresented
        _ = store.original
        _ = store.taskTitle
        _ = store.splitAt
        _ = store.timezone
        _ = store.movesHalf
        _ = store.movedHalf
        _ = store.query
        _ = store.destinationGroups
        _ = store.selectedTaskID
        _ = store.isSearching
        _ = store.searchError
        _ = store.isSubmitting
        _ = store.error
        _ = store.validationMessage
        _ = store.preview
        _ = store.canSubmit
    }

    @MainActor
    func testHalvesNeedAPositiveDurationAtTheStoredMicroseconds() {
        let start = "2024-12-30T10:00:00.123456000Z"
        XCTAssertTrue(hasPositiveWorklogDuration(start: start, end: "2024-12-30T11:00:00.123457000+01:00"))
        XCTAssertFalse(hasPositiveWorklogDuration(start: start, end: "2024-12-30T11:00:00.123456999+01:00"))
        XCTAssertFalse(hasPositiveWorklogDuration(start: start, end: "2024-12-30T10:00:00.123455999Z"))
        XCTAssertTrue(hasPositiveWorklogDuration(start: start, end: "2024-12-30T10:00:01.000000Z"))
        XCTAssertFalse(hasPositiveWorklogDuration(start: start, end: "2024-12-30T09:59:59.999999Z"))
        XCTAssertFalse(hasPositiveWorklogDuration(start: "invalid", end: start))
        XCTAssertFalse(hasPositiveWorklogDuration(start: start, end: "invalid"))
    }

    @MainActor
    func testCompletedWorklogDefaultsToItsMidpointRoundedToTheMinute() async throws {
        let cases = [
            (precise.start, precise.end!, "2024-12-30T09:30:00.000Z"),
            ("2024-12-30T09:00:00.000Z", "2024-12-30T09:03:00.000Z", "2024-12-30T09:02:00.000Z"),
            ("2024-12-30T09:00:00.000Z", "2024-12-30T09:02:40.000Z", "2024-12-30T09:01:00.000Z"),
            ("2024-12-30T09:00:40.000Z", "2024-12-30T09:01:10.000Z", "2024-12-30T09:01:00.000Z"),
            ("2024-12-30T08:59:59.000Z", "2024-12-30T09:00:58.000Z", "2024-12-30T09:00:00.000Z"),
        ]
        for (start, end, expected) in cases {
            let fixture = Fixture()
            defer { fixture.cleanup() }
            _ = try await open(fixture, worklog: completed(start, end))
            let split = fixture.worklogSplit

            XCTAssertEqual(split.splitAt, date(expected), "\(start) to \(end)")
            XCTAssertNil(split.validationMessage, "\(start) to \(end)")
            XCTAssertTrue(split.canSubmit, "\(start) to \(end)")
        }
    }

    @MainActor
    func testCompletedWorklogWithoutAWholeMinuteExplainsWhyItCannotBeSplit() async throws {
        let cases = [
            ("2024-12-30T09:00:10.000Z", "2024-12-30T09:00:50.000Z"),
            ("2024-12-30T09:00:00.000Z", "2024-12-30T09:01:00.000Z"),
            ("2024-12-30T09:00:00.000Z", "2024-12-30T09:00:59.000Z"),
        ]
        for (start, end) in cases {
            let fixture = Fixture()
            defer { fixture.cleanup() }
            _ = try await open(fixture, worklog: completed(start, end))
            let split = fixture.worklogSplit
            let message = "This worklog can't be split, because no whole minute lies between its start and end."
            let operations = fixture.client.operations.count

            XCTAssertEqual(split.validationMessage, message, "\(start) to \(end)")
            XCTAssertNil(split.preview)
            XCTAssertFalse(split.canSubmit)
            split.setSplitAt(date("2024-12-30T09:00:00.000Z"))
            XCTAssertEqual(split.validationMessage, message)
            split.submit()
            XCTAssertEqual(fixture.client.operations.count, operations)
            XCTAssertFalse(split.isSubmitting)
        }
    }

    @MainActor
    func testRunningWorklogDefaultsToTheCurrentTimeRoundedDownToTheMinute() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        fixture.clock.now = date("2025-01-01T00:00:42.500Z")
        _ = try await open(fixture, worklog: running)

        XCTAssertEqual(fixture.worklogSplit.splitAt, date("2025-01-01T00:00:00.000Z"))
        XCTAssertNil(fixture.worklogSplit.validationMessage)
        XCTAssertTrue(fixture.worklogSplit.canSubmit)
    }

    @MainActor
    func testRunningWorklogDefaultsToThePreviousMinuteWhenNowIsOnAMinute() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        _ = try await open(fixture, worklog: running)

        XCTAssertEqual(fixture.worklogSplit.splitAt, date("2024-12-31T23:59:00.000Z"))
        XCTAssertNil(fixture.worklogSplit.validationMessage)
        XCTAssertTrue(fixture.worklogSplit.canSubmit)
    }

    @MainActor
    func testJustStartedWorklogBecomesSplittableOnceAMinutePasses() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        try await fixture.start(TaskListResources(tasks: [firstTask, secondTask], active: activeWorklog))
        fixture.sync.setWindowVisible(true)
        let refresh = try await fixture.client.next()
        refresh.succeed(TaskListResources(tasks: [firstTask, secondTask], active: activeWorklog))
        try await fixture.settled()
        let split = fixture.worklogSplit
        split.open(worklog: activeWorklog)

        XCTAssertEqual(split.splitAt, date("2025-01-01T00:00:00.000Z"))
        XCTAssertEqual(split.validationMessage, "No whole minute lies between the start and now yet.")
        XCTAssertNil(split.preview)
        XCTAssertFalse(split.canSubmit)

        let probe = ObservationProbe { Self.read(split) }
        fixture.advanceClock(by: 1)
        try XCTUnwrap(fixture.scheduler.display).fire()

        XCTAssertTrue(probe.consume())
        XCTAssertNil(split.validationMessage)
        XCTAssertTrue(split.canSubmit)
        XCTAssertEqual(split.preview?.earlier.seconds, 30)
        XCTAssertEqual(split.preview?.later.seconds, 1)
        XCTAssertNil(split.preview?.later.end)

        fixture.advanceClock(by: 5)
        try XCTUnwrap(fixture.scheduler.display).fire()

        XCTAssertTrue(probe.consume())
        XCTAssertEqual(split.preview?.earlier.seconds, 30)
        XCTAssertEqual(split.preview?.later.seconds, 6)
        XCTAssertEqual(split.splitAt, date("2025-01-01T00:00:00.000Z"))
    }

    @MainActor
    func testClockTicksDoNotRedrawACompletedWorklogOrAClosedDialog() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        try await fixture.start(TaskListResources(tasks: [firstTask, secondTask], active: running))
        fixture.sync.setWindowVisible(true)
        let refresh = try await fixture.client.next()
        refresh.succeed(TaskListResources(tasks: [firstTask, secondTask], active: running))
        try await fixture.settled()
        fixture.features.worklogHistory.reload()
        let page = try await fixture.client.next()
        page.succeed(HistoryPage(worklogs: [precise], nextCursor: nil, reset: false))
        try await fixture.settled()
        let split = fixture.worklogSplit
        split.open(worklog: precise)
        let completedDialog = ObservationProbe { Self.read(split) }

        fixture.advanceClock(by: 60)
        try XCTUnwrap(fixture.scheduler.display).fire()

        XCTAssertFalse(completedDialog.consume())
        split.cancel()
        split.open(worklog: running)
        split.cancel()
        let shown = try XCTUnwrap(split.preview)
        let closedDialog = ObservationProbe { Self.read(split) }

        fixture.advanceClock(by: 60)
        try XCTUnwrap(fixture.scheduler.display).fire()

        XCTAssertFalse(closedDialog.consume())
        XCTAssertEqual(split.preview, shown)
    }

    @MainActor
    func testSplitTimeMustLieStrictlyInsideACompletedWorklog() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        _ = try await open(
            fixture, worklog: completed("2024-12-30T09:00:00.000000Z", "2024-12-30T10:00:00.000000Z"))
        let split = fixture.worklogSplit
        let early = "The split time must be after the start."
        let late = "The split time must be before the end."
        let cases: [(String, String?)] = [
            ("2024-12-30T08:59:00.000Z", early),
            ("2024-12-30T09:00:00.000Z", early),
            ("2024-12-30T09:01:00.000Z", nil),
            ("2024-12-30T09:59:00.000Z", nil),
            ("2024-12-30T10:00:00.000Z", late),
            ("2024-12-30T10:01:00.000Z", late),
        ]
        for (value, message) in cases {
            split.setSplitAt(date(value))

            XCTAssertEqual(split.splitAt, date(value), value)
            XCTAssertEqual(split.validationMessage, message, value)
            XCTAssertEqual(split.canSubmit, message == nil, value)
            XCTAssertEqual(split.preview == nil, message != nil, value)
        }
        let operations = fixture.client.operations.count
        split.submit()
        XCTAssertEqual(fixture.client.operations.count, operations)
        XCTAssertFalse(split.isSubmitting)
    }

    @MainActor
    func testSplitBoundariesKeepTheStoredMicroseconds() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        _ = try await open(
            fixture, worklog: completed("2024-12-30T09:00:00.000400Z", "2024-12-30T10:00:00.000400Z"))
        let split = fixture.worklogSplit

        split.setSplitAt(date("2024-12-30T09:00:00.000Z"))
        XCTAssertEqual(split.validationMessage, "The split time must be after the start.")
        split.setSplitAt(date("2024-12-30T10:00:00.000Z"))
        XCTAssertNil(split.validationMessage)
        XCTAssertTrue(split.canSubmit)
    }

    @MainActor
    func testRunningSplitTimeMustLieBetweenTheStartAndNow() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        _ = try await open(fixture, worklog: running)
        let split = fixture.worklogSplit

        split.setSplitAt(date("2024-12-31T23:30:00.000Z"))
        XCTAssertEqual(split.validationMessage, "The split time must be after the start.")
        split.setSplitAt(date("2024-12-31T23:31:00.000Z"))
        XCTAssertNil(split.validationMessage)
        split.setSplitAt(date("2025-01-01T00:00:00.000Z"))
        XCTAssertEqual(split.validationMessage, "The split time must be before now.")
        XCTAssertFalse(split.canSubmit)

        // Choosing a time reads the clock, without waiting for a tick.
        fixture.advanceClock(by: 90)
        split.setSplitAt(date("2025-01-01T00:01:00.000Z"))
        XCTAssertNil(split.validationMessage)
        XCTAssertTrue(split.canSubmit)
    }

    @MainActor
    func testSwitchingTasksKeepsTheChosenTimeAndSplitsTheStoppedWorklog() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        _ = try await open(fixture, worklog: running)
        fixture.worklogSplit.setSplitAt(date("2024-12-31T23:45:00.000Z"))

        fixture.features.tracking.startTracking(taskID: secondTask.id)
        let start = try await fixture.client.next()
        let end = "2025-01-01T00:00:00.123456Z"
        let started = WorklogItem(id: "started", taskId: secondTask.id, start: end, end: nil)
        // Another client changed the start as well. The server has to refuse the split, so the dialog keeps its own.
        let stopped = WorklogItem(
            id: running.id, taskId: running.taskId, start: "2024-12-31T23:35:00.000000Z", end: end)
        start.succeed(TaskListResources(tasks: [firstTask, secondTask], active: started), stopped: stopped)
        try await fixture.waitUntil("the end in the dialog") {
            fixture.worklogSplit.preview?.later.end == parseTimestamp(end)
        }

        fixture.worklogSplit.submit()
        var command = try await fixture.client.next()
        while case .history = command.operation { command = try await fixture.client.next() }
        XCTAssertEqual(
            command.operation,
            .split(
                expected: WorklogItem(id: running.id, taskId: running.taskId, start: running.start, end: end),
                at: "2024-12-31T23:45:00.000Z", move: nil, occurredAt: "2025-01-01T00:00:00.000Z"))
    }

    @MainActor
    func testAStoppedWorklogChangesOnlyTheOpenDialogThatShowsIt() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        _ = try await open(fixture)
        let split = fixture.worklogSplit
        let stopped = WorklogItem(
            id: running.id, taskId: running.taskId, start: running.start, end: "2024-12-31T23:45:00.000000Z")
        split.acceptStopped(stopped)
        XCTAssertEqual(split.original, precise)

        split.cancel()
        split.open(worklog: running)
        split.cancel()
        split.acceptStopped(stopped)
        XCTAssertEqual(split.original, running, "The content stays during the dismissal.")

        // A switch can be backdated to before the chosen split time.
        split.open(worklog: running)
        split.acceptStopped(stopped)
        XCTAssertEqual(split.validationMessage, "The split time must be before the end.")
        XCTAssertFalse(split.canSubmit)
    }

    @MainActor
    func testSubmittingChecksARunningSplitTimeAgainstTheTimeOfTheRequest() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        _ = try await open(fixture, worklog: running)
        let split = fixture.worklogSplit
        XCTAssertTrue(split.canSubmit)
        let operations = fixture.client.operations.count

        // The clock was set back after the dialog opened.
        fixture.clock.now = date("2024-12-31T23:58:00.000Z")
        split.submit()

        XCTAssertFalse(split.isSubmitting)
        XCTAssertEqual(split.validationMessage, "The split time must be before now.")
        XCTAssertEqual(fixture.client.operations.count, operations)

        fixture.clock.now = date("2025-01-01T00:02:03.000Z")
        split.submit()
        let command = try await fixture.client.next()
        XCTAssertEqual(
            command.operation,
            .split(
                expected: running, at: "2024-12-31T23:59:00.000Z", move: nil,
                occurredAt: "2025-01-01T00:02:03.000Z"))
    }

    @MainActor
    func testSplitTimeIsTruncatedToTheMinute() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        _ = try await open(fixture)

        fixture.worklogSplit.setSplitAt(date("2024-12-30T09:15:59.900Z"))

        XCTAssertEqual(fixture.worklogSplit.splitAt, date("2024-12-30T09:15:00.000Z"))
    }

    @MainActor
    func testPreviewShowsBothHalvesWithTheirDurationsAndTasks() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        _ = try await open(fixture)
        let split = fixture.worklogSplit

        var preview = try XCTUnwrap(split.preview)
        XCTAssertEqual(preview.earlier.start, date(precise.start))
        XCTAssertEqual(preview.earlier.end, date("2024-12-30T09:30:00.000Z"))
        XCTAssertEqual(preview.earlier.seconds, 29 * 60 + 47)
        XCTAssertEqual(preview.earlier.duration, DurationText(seconds: 29 * 60 + 47))
        XCTAssertEqual(preview.earlier.taskTitle, firstTask.name)
        XCTAssertEqual(preview.later.start, date("2024-12-30T09:30:00.000Z"))
        XCTAssertEqual(preview.later.end, date(precise.end!))
        XCTAssertEqual(preview.later.seconds, 30 * 60 + 45)
        XCTAssertEqual(preview.later.taskTitle, firstTask.name)

        split.setSplitAt(date("2024-12-30T09:50:00.000Z"))

        preview = try XCTUnwrap(split.preview)
        XCTAssertEqual(preview.earlier.seconds, 49 * 60 + 47)
        XCTAssertEqual(preview.later.seconds, 10 * 60 + 45)
    }

    @MainActor
    func testPreviewNamesTheDestinationOfTheMovedHalf() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        _ = try await open(fixture)
        let split = fixture.worklogSplit

        split.setMovesHalf(true)
        XCTAssertEqual(split.preview?.earlier.taskTitle, firstTask.name)
        XCTAssertNil(try XCTUnwrap(split.preview).later.taskTitle)
        let search = try await fixture.client.next()
        try await loadCandidates(fixture, search, [secondTask, thirdTask])

        XCTAssertEqual(split.preview?.earlier.taskTitle, firstTask.name)
        XCTAssertEqual(split.preview?.later.taskTitle, secondTask.name)
        split.select(taskID: thirdTask.id)
        XCTAssertEqual(split.preview?.later.taskTitle, thirdTask.name)
        split.setMovedHalf(.earlier)
        XCTAssertEqual(split.preview?.earlier.taskTitle, thirdTask.name)
        XCTAssertEqual(split.preview?.later.taskTitle, firstTask.name)
        split.setMovesHalf(false)
        XCTAssertEqual(split.preview?.earlier.taskTitle, firstTask.name)
        XCTAssertEqual(split.preview?.later.taskTitle, firstTask.name)
    }

    @MainActor
    func testPreviewNamesTheProjectsOfBothTasks() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        let projects = [
            ProjectItem(id: "acme", name: "Acme", archived: false),
            ProjectItem(id: "globex", name: "Globex", archived: false),
        ]
        let tasks = projects.map {
            TaskItem(id: "\($0.id)-review", name: "Code review", archived: false, latestStart: nil, projectId: $0.id)
        }
        try await fixture.start(TaskListResources(tasks: tasks, projects: projects, active: nil))
        let split = fixture.worklogSplit
        split.open(
            worklog: WorklogItem(id: precise.id, taskId: "acme-review", start: precise.start, end: precise.end))
        split.setMovesHalf(true)
        try await loadCandidates(fixture, try await fixture.client.next(), [tasks[1]])

        XCTAssertEqual(split.taskTitle, "Code review · Acme")
        XCTAssertEqual(split.preview?.earlier.taskTitle, "Code review · Acme")
        XCTAssertEqual(split.preview?.later.taskTitle, "Code review · Globex")
    }

    @MainActor
    func testOpeningStartsWithoutAMoveAndSearchesOnlyWhenTheMoveIsTurnedOn() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        _ = try await open(fixture)
        let split = fixture.worklogSplit

        XCTAssertEqual(split.taskTitle, firstTask.name)
        XCTAssertFalse(split.movesHalf)
        XCTAssertEqual(split.movedHalf, .later)
        XCTAssertFalse(split.isSearching)
        XCTAssertTrue(split.canSubmit)
        split.setMovesHalf(false)
        XCTAssertEqual(searches(fixture), 0)

        split.setMovesHalf(true)
        XCTAssertTrue(split.isSearching)
        XCTAssertFalse(split.canSubmit)
        let search = try await fixture.client.next()
        XCTAssertEqual(search.operation, .candidates(source: firstTask.id, query: ""))
        split.setMovesHalf(true)
        XCTAssertEqual(searches(fixture), 1)
        try await loadCandidates(fixture, search, [secondTask])

        XCTAssertEqual(split.destinationGroups.taskIDs, [secondTask.id])
        XCTAssertEqual(split.selectedTaskID, secondTask.id)
        XCTAssertTrue(split.canSubmit)
    }

    @MainActor
    func testSuccessfulSplitClosesTheEditorThenReloadsTheTaskListAndHistory() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        let log = try await open(fixture)
        fixture.worklogSplit.submit()
        XCTAssertTrue(fixture.worklogSplit.isSubmitting)
        let command = try await fixture.client.next()
        XCTAssertEqual(
            command.operation,
            .split(
                expected: log, at: "2024-12-30T09:30:00.000Z", move: nil, occurredAt: "2025-01-01T00:00:00.000Z"))
        let result = halves(of: log, at: "2024-12-30T09:30:00.000000Z")
        command.divided(result, resources: resources)
        let history = try await fixture.client.next()
        XCTAssertEqual(history.operation, .history(task: firstTask.id, cursor: nil))
        XCTAssertFalse(fixture.worklogSplit.isPresented)
        XCTAssertFalse(fixture.worklogSplit.isSubmitting)
        XCTAssertEqual(fixture.features.worklogHistory.worklogs, [log])
        history.succeed(HistoryPage(worklogs: [result.later, result.earlier], nextCursor: nil, reset: false))
        try await fixture.settled()

        XCTAssertEqual(fixture.features.worklogHistory.worklogs, [result.later, result.earlier])
        XCTAssertNil(fixture.worklogSplit.error)
        XCTAssertEqual(fixture.worklogSplit.original, log)
        XCTAssertEqual(
            Array(fixture.client.operations.suffix(3)),
            [
                command.operation, .refresh(fixture.features.connection.settings),
                .history(task: firstTask.id, cursor: nil),
            ])
        XCTAssertEqual(splits(fixture), 1)
    }

    @MainActor
    func testRunningSplitCanMoveTrackingToTheDestination() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        let log = try await open(fixture, worklog: running)
        try await enableMove(fixture)
        fixture.worklogSplit.submit()
        let command = try await fixture.client.next()
        XCTAssertEqual(
            command.operation,
            .split(
                expected: log, at: "2024-12-31T23:59:00.000Z",
                move: WorklogSplitMove(half: .later, destinationTaskID: secondTask.id),
                occurredAt: "2025-01-01T00:00:00.000Z"))
        let result = halves(of: log, at: "2024-12-31T23:59:00.000000Z", laterTask: secondTask.id)
        command.divided(result, resources: TaskListResources(tasks: [firstTask, secondTask], active: result.later))
        // The new running worklog reloads the history, and the reload after the write supersedes that request.
        let superseded = try await fixture.client.next()
        XCTAssertEqual(superseded.operation, .history(task: firstTask.id, cursor: nil))
        superseded.succeed(emptyPage)
        try await finishHistory(fixture, rows: [result.earlier])

        XCTAssertEqual(fixture.features.tracking.active, result.later)
        XCTAssertEqual(fixture.features.menuSources.read().runningTaskName, secondTask.name)
        XCTAssertFalse(fixture.worklogSplit.isPresented)
    }

    @MainActor
    func testEarlierHalfCanMoveToTheDestination() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        let log = try await open(fixture)
        try await enableMove(fixture)
        fixture.worklogSplit.setMovedHalf(.earlier)
        fixture.worklogSplit.submit()
        let command = try await fixture.client.next()

        XCTAssertEqual(
            command.operation,
            .split(
                expected: log, at: "2024-12-30T09:30:00.000Z",
                move: WorklogSplitMove(half: .earlier, destinationTaskID: secondTask.id),
                occurredAt: "2025-01-01T00:00:00.000Z"))
    }

    @MainActor
    func testTurningTheMoveOffSendsASplitWithoutADestination() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        let log = try await open(fixture)
        try await enableMove(fixture)
        fixture.worklogSplit.setMovesHalf(false)
        fixture.worklogSplit.submit()
        let command = try await fixture.client.next()

        XCTAssertEqual(
            command.operation,
            .split(
                expected: log, at: "2024-12-30T09:30:00.000Z", move: nil, occurredAt: "2025-01-01T00:00:00.000Z"))
    }

    @MainActor
    func testAnUnansweredOrFailedSearchDoesNotBlockASplitWithoutAMove() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        _ = try await open(fixture)
        let split = fixture.worklogSplit
        split.setMovesHalf(true)
        let search = try await fixture.client.next()
        XCTAssertFalse(split.canSubmit)
        split.setMovesHalf(false)
        XCTAssertTrue(split.canSubmit)
        search.fail(BridgeFailure(message: "Search unavailable"))
        try await searchFinished(fixture)
        XCTAssertTrue(split.canSubmit)
        XCTAssertNil(split.error)
    }

    @MainActor
    func testTurningTheMoveOnAgainSearchesWithTheKeptQueryAndDropsTheOlderSearch() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        _ = try await open(fixture)
        let split = fixture.worklogSplit
        try await enableMove(fixture)
        split.setQuery("sec")
        let older = try await fixture.client.next()
        split.setMovesHalf(false)
        split.setMovesHalf(true)
        XCTAssertNil(split.selectedTaskID)
        let latest = try await fixture.client.next()
        XCTAssertEqual(latest.operation, .candidates(source: firstTask.id, query: "sec"))
        older.found([thirdTask.id])
        try await fixture.replyHandled()
        XCTAssertTrue(split.isSearching)
        XCTAssertEqual(split.destinationGroups.taskIDs, [secondTask.id])
        try await loadCandidates(fixture, latest)
        XCTAssertEqual(split.selectedTaskID, secondTask.id)
    }

    @MainActor
    func testEachQuerySendsASearchAndOutdatedResponsesAreIgnored() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        _ = try await open(fixture)
        let split = fixture.worklogSplit
        try await enableMove(fixture)
        split.setQuery("s")
        let first = try await fixture.client.next()
        XCTAssertEqual(first.operation, .candidates(source: firstTask.id, query: "s"))
        split.setQuery("se")
        let latest = try await fixture.client.next()
        split.setQuery("se")
        XCTAssertEqual(searches(fixture), 3)
        XCTAssertEqual(split.destinationGroups.taskIDs, [secondTask.id])
        XCTAssertNil(split.selectedTaskID)
        XCTAssertFalse(split.canSubmit)
        split.select(taskID: secondTask.id)
        split.moveSelection(by: 1)
        XCTAssertNil(split.selectedTaskID)
        let operations = fixture.client.operations.count
        split.submit()
        XCTAssertEqual(fixture.client.operations.count, operations)

        first.fail(BridgeFailure(message: "Outdated failure"))
        try await fixture.replyHandled()
        XCTAssertNil(split.searchError)
        XCTAssertTrue(split.isSearching)
        XCTAssertEqual(split.destinationGroups.taskIDs, [secondTask.id])
        try await loadCandidates(fixture, latest)
        XCTAssertEqual(split.selectedTaskID, secondTask.id)
        XCTAssertTrue(split.canSubmit)
    }

    @MainActor
    func testSearchFailureCanBeRetriedAndEmptyResultsCannotSubmit() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        _ = try await open(fixture)
        let split = fixture.worklogSplit
        try await enableMove(fixture)
        split.setQuery("missing")
        let search = try await fixture.client.next()
        search.fail(BridgeFailure(message: "Search unavailable"))
        try await searchFinished(fixture)
        XCTAssertEqual(split.searchError, "Search unavailable")
        XCTAssertEqual(split.destinationGroups.taskIDs, [])
        XCTAssertNil(split.error)
        XCTAssertFalse(split.canSubmit)
        // Editing the time keeps the search failure and its retry.
        split.setSplitAt(date("2024-12-30T09:20:00.000Z"))
        XCTAssertEqual(split.searchError, "Search unavailable")
        split.retryCandidates()
        XCTAssertNil(split.searchError)
        XCTAssertTrue(split.isSearching)
        let retry = try await fixture.client.next()
        XCTAssertEqual(retry.operation, .candidates(source: firstTask.id, query: "missing"))
        try await loadCandidates(fixture, retry, [])
        XCTAssertNil(split.searchError)
        XCTAssertNil(split.selectedTaskID)
        XCTAssertFalse(split.canSubmit)
        split.moveSelection(by: 1)
        XCTAssertNil(split.selectedTaskID)
    }

    @MainActor
    func testSearchActionsWithoutAMoveSendNothingAndKeepTheWriteError() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        let log = try await open(fixture)
        let split = fixture.worklogSplit
        try await rejectSplit(fixture, with: BridgeFailure(message: "Rejected"), log: log)
        XCTAssertEqual(split.error, "Rejected")

        split.retryCandidates()
        split.setQuery("Second")
        split.select(taskID: secondTask.id)
        split.moveSelection(by: 1)

        XCTAssertEqual(searches(fixture), 0)
        XCTAssertFalse(split.isSearching)
        XCTAssertEqual(split.error, "Rejected")
    }

    @MainActor
    func testRetryClearsTheWriteError() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        let log = try await open(fixture)
        let split = fixture.worklogSplit
        try await enableMove(fixture)
        try await rejectSplit(fixture, with: BridgeFailure(message: "Rejected"), log: log)
        XCTAssertEqual(split.error, "Rejected")

        split.retryCandidates()

        XCTAssertNil(split.error)
        XCTAssertTrue(split.isSearching)
        let retry = try await fixture.client.next()
        XCTAssertEqual(retry.operation, .candidates(source: firstTask.id, query: ""))
        try await loadCandidates(fixture, retry)
    }

    @MainActor
    func testRetryIsIgnoredWhileTheDialogIsClosed() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        _ = try await open(fixture)
        try await enableMove(fixture)
        fixture.worklogSplit.cancel()
        let before = searches(fixture)

        fixture.worklogSplit.retryCandidates()

        XCTAssertEqual(searches(fixture), before)
    }

    @MainActor
    func testSearchReplyThatArrivesAfterCloseAndReopenIsDropped() async throws {
        for failure in [false, true] {
            let fixture = Fixture()
            defer { fixture.cleanup() }
            _ = try await open(fixture)
            let split = fixture.worklogSplit
            split.setMovesHalf(true)
            let stale = try await fixture.client.next()
            split.cancel()
            split.open(worklog: precise)
            XCTAssertFalse(split.movesHalf)
            XCTAssertFalse(split.isSearching)

            if failure {
                stale.fail(BridgeFailure(message: "Stale failure"))
            } else {
                stale.found([secondTask.id])
            }
            try await fixture.replyHandled()

            XCTAssertEqual(split.destinationGroups.taskIDs, [], "failure: \(failure)")
            XCTAssertNil(split.selectedTaskID, "failure: \(failure)")
            XCTAssertNil(split.searchError, "failure: \(failure)")
            XCTAssertFalse(split.isSearching, "failure: \(failure)")
        }
    }

    @MainActor
    func testKeyboardSelectionMovesFromTheSelectedCandidateAndStopsAtTheBounds() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        let candidates = [secondTask, thirdTask, fourthTask]
        _ = try await open(fixture)
        try await enableMove(fixture, candidates: candidates)
        let split = fixture.worklogSplit
        split.select(taskID: candidates[1].id)

        split.moveSelection(by: 1)
        XCTAssertEqual(split.selectedTaskID, candidates[2].id)
        split.moveSelection(by: 1)
        XCTAssertEqual(split.selectedTaskID, candidates[2].id)
        split.moveSelection(by: -1)
        XCTAssertEqual(split.selectedTaskID, candidates[1].id)
        split.moveSelection(by: -2)
        XCTAssertEqual(split.selectedTaskID, candidates[0].id)
        split.moveSelection(by: -1)
        XCTAssertEqual(split.selectedTaskID, candidates[0].id)
        split.select(taskID: "missing")
        XCTAssertEqual(split.selectedTaskID, candidates[0].id)
    }

    @MainActor
    func testEveryFailureKindShowsTheMessageKeepsTheDraftAndReloads() async throws {
        let kinds = [
            "worklog_changed", "worklog_not_found", "worklog_overlap", "destination_unavailable", "general",
            "unavailable", "protocol", "conflict",
        ]
        for kind in kinds {
            let fixture = Fixture()
            defer { fixture.cleanup() }
            let log = try await open(fixture)
            try await enableMove(fixture)
            let split = fixture.worklogSplit
            split.setSplitAt(date("2024-12-30T09:10:00.000Z"))

            try await rejectSplit(
                fixture, with: BridgeFailure(message: "Rejected as \(kind)", kind: kind), log: log)

            XCTAssertEqual(split.error, "Rejected as \(kind)", kind)
            XCTAssertTrue(split.isPresented, kind)
            XCTAssertFalse(split.isSubmitting, kind)
            XCTAssertEqual(split.original, log, kind)
            XCTAssertEqual(split.splitAt, date("2024-12-30T09:10:00.000Z"), kind)
            XCTAssertEqual(split.selectedTaskID, secondTask.id, kind)
            XCTAssertTrue(split.canSubmit, kind)
            XCTAssertEqual(splits(fixture), 1, kind)

            split.submit()
            XCTAssertNil(split.error, kind)
            let retry = try await fixture.client.next()
            XCTAssertEqual(
                retry.operation,
                .split(
                    expected: log, at: "2024-12-30T09:10:00.000Z",
                    move: WorklogSplitMove(half: .later, destinationTaskID: secondTask.id),
                    occurredAt: "2025-01-01T00:00:00.000Z"), kind)
        }
    }

    @MainActor
    func testUncertainFailureAsksTheUserToCheckTheReloadedData() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        let log = try await open(fixture)

        try await rejectSplit(fixture, with: BridgeFailure(message: "Response lost", uncertain: true), log: log)

        XCTAssertEqual(
            fixture.worklogSplit.error,
            "Could not confirm the change. Check the reloaded data before trying again. Response lost")
        XCTAssertFalse(fixture.features.connection.stale)
        XCTAssertEqual(splits(fixture), 1)
    }

    @MainActor
    func testFailedReloadAfterARejectedSplitKeepsTheDialogAndMarksTheConnectionStale() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        let log = try await open(fixture, worklog: running)
        fixture.worklogSplit.submit()
        let command = try await fixture.client.next()
        command.fail(BridgeFailure(message: "Split rejected", kind: "conflict"))
        let reload = try await fixture.client.next()
        reload.fail(BridgeFailure(message: "Server offline", kind: "unavailable"))
        let history = try await fixture.client.next()
        history.fail(BridgeFailure(message: "Server offline", kind: "unavailable"))
        try await fixture.settled()

        XCTAssertTrue(fixture.features.connection.stale)
        XCTAssertEqual(fixture.worklogSplit.error, "Split rejected")
        XCTAssertEqual(fixture.worklogSplit.original, log)
        XCTAssertTrue(fixture.worklogSplit.canSubmit)
    }

    @MainActor
    func testEveryEditClearsTheWriteError() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        let log = try await open(fixture)
        let split = fixture.worklogSplit
        try await enableMove(fixture)
        let failure = BridgeFailure(message: "Split rejected", kind: "conflict")
        let edits: [(String, @MainActor () -> Void)] = [
            ("time", { split.setSplitAt(self.date("2024-12-30T09:10:00.000Z")) }),
            ("half", { split.setMovedHalf(.earlier) }),
            ("destination", { split.select(taskID: secondTask.id) }),
            ("keyboard", { split.moveSelection(by: 1) }),
            ("toggle", { split.setMovesHalf(false) }),
        ]
        for (name, edit) in edits {
            try await rejectSplit(fixture, with: failure, log: log)
            XCTAssertEqual(split.error, "Split rejected", name)
            edit()
            XCTAssertNil(split.error, name)
        }
        split.setMovesHalf(true)
        try await loadCandidates(fixture, try await fixture.client.next())
        try await rejectSplit(fixture, with: failure, log: log)
        split.setQuery("second")
        XCTAssertNil(split.error)
        try await loadCandidates(fixture, try await fixture.client.next())
    }

    @MainActor
    func testSubmittingBlocksEveryEditAndOtherDialogs() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        let log = try await open(fixture)
        try await enableMove(fixture)
        let split = fixture.worklogSplit
        XCTAssertFalse(fixture.features.presentationGate.canPresent)
        XCTAssertTrue(fixture.features.presentationGate.showsSheet)
        split.submit()
        let command = try await fixture.client.next()
        let operations = fixture.client.operations.count

        XCTAssertTrue(split.isSubmitting)
        XCTAssertFalse(split.canEdit)
        XCTAssertFalse(split.canSubmit)
        split.submit()
        split.cancel()
        split.setSplitAt(date("2024-12-30T09:10:00.000Z"))
        split.setMovesHalf(false)
        split.setMovedHalf(.earlier)
        split.setQuery("ignored")
        split.retryCandidates()
        split.select(taskID: "ignored")
        split.moveSelection(by: 1)

        XCTAssertTrue(split.isPresented)
        XCTAssertEqual(split.splitAt, date("2024-12-30T09:30:00.000Z"))
        XCTAssertTrue(split.movesHalf)
        XCTAssertEqual(split.movedHalf, .later)
        XCTAssertEqual(split.query, "")
        XCTAssertEqual(split.selectedTaskID, secondTask.id)
        XCTAssertEqual(fixture.client.operations.count, operations)

        command.divided(halves(of: log, at: "2024-12-30T09:30:00.000000Z"), resources: resources)
        try await finishHistory(fixture, rows: [log])
        XCTAssertTrue(fixture.features.presentationGate.canPresent)
        XCTAssertFalse(fixture.features.presentationGate.showsSheet)
    }

    @MainActor
    func testClosedDialogKeepsItsContentUntilTheNextOpenAndSendsNothing() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        let log = try await open(fixture)
        let split = fixture.worklogSplit
        try await enableMove(fixture)
        split.setMovedHalf(.earlier)
        split.setSplitAt(date("2024-12-30T09:10:00.000Z"))
        split.setQuery("second")
        try await loadCandidates(fixture, try await fixture.client.next())
        try await rejectSplit(fixture, with: BridgeFailure(message: "Split rejected"), log: log)
        split.setQuery("other")
        try await fixture.client.next().fail(BridgeFailure(message: "Search failed"))
        try await searchFinished(fixture)
        let operations = fixture.client.operations.count

        split.cancel()

        XCTAssertFalse(split.isPresented)
        XCTAssertEqual(split.original, log)
        XCTAssertEqual(split.splitAt, date("2024-12-30T09:10:00.000Z"))
        XCTAssertTrue(split.movesHalf)
        XCTAssertEqual(split.query, "other")
        XCTAssertEqual(split.searchError, "Search failed")
        XCTAssertFalse(split.canEdit)
        XCTAssertFalse(split.canSubmit)
        split.setSplitAt(date("2024-12-30T09:20:00.000Z"))
        split.setMovesHalf(false)
        split.setMovedHalf(.later)
        split.setQuery("Hidden query")
        split.retryCandidates()
        split.submit()
        XCTAssertEqual(split.splitAt, date("2024-12-30T09:10:00.000Z"))
        XCTAssertTrue(split.movesHalf)
        XCTAssertEqual(split.movedHalf, .earlier)
        XCTAssertEqual(split.query, "other")
        XCTAssertEqual(fixture.client.operations.count, operations)

        split.open(worklog: log)

        XCTAssertTrue(split.isPresented)
        XCTAssertEqual(split.splitAt, date("2024-12-30T09:30:00.000Z"))
        XCTAssertFalse(split.movesHalf)
        XCTAssertEqual(split.movedHalf, .later)
        XCTAssertEqual(split.query, "")
        XCTAssertEqual(split.destinationGroups.taskIDs, [])
        XCTAssertNil(split.selectedTaskID)
        XCTAssertFalse(split.isSearching)
        XCTAssertNil(split.searchError)
        XCTAssertNil(split.error)
        XCTAssertEqual(fixture.client.operations.count, operations)
    }

    @MainActor
    func testCancelledDialogIgnoresLateCandidatesAndFailures() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        _ = try await open(fixture)
        let split = fixture.worklogSplit
        split.setMovesHalf(true)
        let first = try await fixture.client.next()
        split.setQuery("later")
        let second = try await fixture.client.next()
        split.cancel()

        second.found([secondTask.id])
        try await fixture.replyHandled()
        XCTAssertEqual(split.destinationGroups.taskIDs, [])
        first.fail(BridgeFailure(message: "Late failure"))
        try await fixture.replyHandled()
        XCTAssertNil(split.searchError)

        split.open(worklog: precise)
        split.setMovesHalf(true)
        let third = try await fixture.client.next()
        split.cancel()
        third.fail(BridgeFailure(message: "Late failure"))
        try await fixture.replyHandled()
        XCTAssertNil(split.searchError)
        XCTAssertTrue(split.isSearching)
    }

    @MainActor
    func testOpeningWhileADialogShowsKeepsTheDraft() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        let log = try await open(fixture)
        let split = fixture.worklogSplit
        split.setSplitAt(date("2024-12-30T09:10:00.000Z"))
        XCTAssertFalse(fixture.features.presentationGate.canPresent)

        split.open(worklog: log)

        XCTAssertEqual(split.splitAt, date("2024-12-30T09:10:00.000Z"))
        split.cancel()
        XCTAssertTrue(fixture.features.presentationGate.canPresent)
        fixture.taskCreation.open()
        XCTAssertFalse(fixture.features.presentationGate.canPresent)
        split.open(worklog: log)
        XCTAssertFalse(split.isPresented)
    }

    @MainActor
    func testOpeningKeepsTheRequestedTimeZone() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        let log = try await open(fixture)
        fixture.worklogSplit.cancel()
        let zone = try XCTUnwrap(TimeZone(identifier: "Asia/Kathmandu"))

        fixture.worklogSplit.open(worklog: log, timezone: zone)

        XCTAssertEqual(fixture.worklogSplit.timezone, zone)
        XCTAssertEqual(fixture.worklogSplit.splitAt, date("2024-12-30T09:30:00.000Z"))
    }

    @MainActor
    func testUnreadableTimestampsKeepTheDialogClosed() async throws {
        let cases = [
            completed("not a time", "2024-12-30T10:00:00.000Z"),
            completed("2024-12-30T09:00:00.000Z", "not a time"),
        ]
        for log in cases {
            let fixture = Fixture()
            defer { fixture.cleanup() }
            try await fixture.start(resources)
            fixture.features.worklogHistory.reload()
            try await fixture.client.next().succeed(HistoryPage(worklogs: [log], nextCursor: nil, reset: false))
            try await fixture.settled()

            fixture.worklogSplit.open(worklog: log)

            XCTAssertFalse(fixture.worklogSplit.isPresented, "\(log.start) to \(log.end ?? "")")
        }
    }

    @MainActor
    func testSourceTaskMissingFromTheCatalogShowsAnUnknownTask() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        let log = WorklogItem(id: "running", taskId: "gone", start: running.start, end: nil)
        try await fixture.start(TaskListResources(tasks: [firstTask], active: log))

        fixture.worklogSplit.open(worklog: log)

        XCTAssertEqual(fixture.worklogSplit.taskTitle, "Unknown task")
    }

    @MainActor
    func testSplitChangesDoNotRedrawHistory() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        _ = try await open(fixture)
        let content = ObservationProbe { ViewReads.content(fixture.features) }
        fixture.worklogSplit.setSplitAt(date("2024-12-30T09:10:00.000Z"))
        try await enableMove(fixture)
        fixture.worklogSplit.cancel()

        XCTAssertFalse(content.consume())
    }
}
