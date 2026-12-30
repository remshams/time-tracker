import Foundation
import XCTest
@testable import TrackerClient

final class WorklogCorrectionTests: XCTestCase {
    private let preciseLog = WorklogItem(
        id: "precise-log", taskId: firstTask.id,
        start: "2024-12-30T09:00:12.123456Z",
        end: "2024-12-30T10:00:45.654321Z")
    private let resources = TaskListResources(tasks: [firstTask, secondTask], active: nil)

    @MainActor
    private func openCompleted(
        _ fixture: Fixture, worklog: WorklogItem? = nil, timezone: TimeZone = .current
    ) async throws -> WorklogItem {
        let log = worklog ?? preciseLog
        try await fixture.start(TaskListResources(tasks: [firstTask, secondTask], active: nil))
        fixture.features.worklogHistory.reload()
        let history = try await fixture.client.next()
        history.succeed(HistoryPage(worklogs: [log], nextCursor: "older", reset: false))
        try await fixture.settled()
        fixture.worklogCorrection.open(worklog: log, timezone: timezone)
        return log
    }

    /// Answers the history reload that follows a correction and waits for the sync to settle.
    @MainActor
    private func finishHistory(
        _ fixture: Fixture, task: String = firstTask.id, rows: [WorklogItem]
    ) async throws {
        let history = try await fixture.client.next()
        XCTAssertEqual(history.operation, .history(task: task, cursor: nil))
        try await fixture.update("the reloaded history") {
            history.succeed(HistoryPage(worklogs: rows, nextCursor: nil, reset: false))
        } until: {
            !fixture.features.worklogHistory.isLoading
        }
    }

    @MainActor
    private func corrections(_ fixture: Fixture) -> Int {
        fixture.client.operations.filter {
            if case .correct = $0 { return true }
            return false
        }.count
    }

    @MainActor
    func testTheDialogExpectsTheWorklogItWasGivenOverTheHistoryCopy() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        try await openCompleted(fixture)
        fixture.worklogCorrection.cancel()
        let shown = WorklogItem(
            id: preciseLog.id, taskId: preciseLog.taskId, start: "2024-12-30T08:15:00.000000Z", end: preciseLog.end)
        fixture.worklogCorrection.open(worklog: shown)
        XCTAssertEqual(fixture.worklogCorrection.original, shown)
        XCTAssertEqual(fixture.worklogCorrection.start, parseTimestamp(shown.start))
    }

    @MainActor
    func testCancellationKeepsTheContentUntilAnotherWorklogOpens() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        let log = try await openCompleted(fixture)
        fixture.rules.previewAnswer = problem("endBeforeStart", "End must be after Start.")
        let draft = try XCTUnwrap(parseTimestamp("2024-12-30T11:00:00.000Z"))
        fixture.worklogCorrection.setStart(draft)
        fixture.worklogCorrection.submit()

        fixture.worklogCorrection.cancel()
        XCTAssertFalse(fixture.worklogCorrection.isPresented)
        XCTAssertFalse(fixture.worklogCorrection.canEdit)
        XCTAssertFalse(fixture.worklogCorrection.canSubmit)
        XCTAssertEqual(fixture.worklogCorrection.original, log)
        XCTAssertEqual(fixture.worklogCorrection.taskName, firstTask.name)
        XCTAssertEqual(fixture.worklogCorrection.start, draft)
        XCTAssertEqual(fixture.worklogCorrection.error, "End must be after Start.")
        XCTAssertTrue(fixture.features.presentationGate.canPresent)

        let operations = fixture.client.operations.count
        fixture.worklogCorrection.setStart(fixture.clock.now)
        fixture.worklogCorrection.submit()
        XCTAssertEqual(fixture.worklogCorrection.start, draft)
        XCTAssertEqual(fixture.client.operations.count, operations)

        fixture.sync.refresh()
        let refresh = try await fixture.client.next()
        let running = WorklogItem(
            id: "running-log", taskId: secondTask.id,
            start: "2024-12-31T23:58:12.123456Z", end: nil)
        refresh.succeed(TaskListResources(tasks: [firstTask, secondTask], active: running))
        try await fixture.settled()
        XCTAssertEqual(fixture.worklogCorrection.original, log)

        fixture.worklogCorrection.open(worklog: running)
        XCTAssertTrue(fixture.worklogCorrection.isPresented)
        XCTAssertEqual(fixture.worklogCorrection.original, running)
        XCTAssertNil(fixture.worklogCorrection.error)
        XCTAssertEqual(fixture.worklogCorrection.taskName, secondTask.name)
        XCTAssertEqual(fixture.worklogCorrection.start, parseTimestamp(running.start))
        XCTAssertNil(fixture.worklogCorrection.end)
    }

    @MainActor
    func testSuccessfulSaveKeepsTheContentDuringDismissal() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        let log = try await openCompleted(fixture)
        let draft = try XCTUnwrap(parseTimestamp("2024-12-30T08:45:00.000Z"))
        fixture.worklogCorrection.setStart(draft)
        fixture.worklogCorrection.submit()
        let command = try await fixture.client.next()
        XCTAssertTrue(fixture.worklogCorrection.isSubmitting)
        let corrected = WorklogItem(
            id: log.id, taskId: log.taskId,
            start: "2024-12-30T08:45:00.000000Z", end: log.end)
        command.corrected(worklog: corrected, resources: resources)
        let history = try await fixture.client.next()
        XCTAssertFalse(fixture.worklogCorrection.isPresented)
        XCTAssertFalse(fixture.worklogCorrection.isSubmitting)
        XCTAssertFalse(fixture.worklogCorrection.canSubmit)
        XCTAssertEqual(fixture.worklogCorrection.original, log)
        XCTAssertEqual(fixture.worklogCorrection.start, draft)
        history.succeed(HistoryPage(worklogs: [corrected], nextCursor: nil, reset: false))
        try await fixture.settled()
        XCTAssertEqual(fixture.worklogCorrection.start, draft)
        fixture.worklogCorrection.open(worklog: corrected)
        XCTAssertEqual(fixture.worklogCorrection.original, corrected)
        XCTAssertFalse(fixture.worklogCorrection.isSubmitting)
    }

    @MainActor
    func testCompletedEditSendsCorrectionFirstThenReloadsTaskListAndHistory() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        let log = try await openCompleted(fixture)
        XCTAssertEqual(fixture.worklogCorrection.original, log)
        XCTAssertEqual(fixture.worklogCorrection.taskName, firstTask.name)
        XCTAssertFalse(fixture.worklogCorrection.canSubmit)
        fixture.worklogCorrection.setStart(parseTimestamp("2024-12-30T08:45:59.999Z")!)
        fixture.worklogCorrection.submit()
        let command = try await fixture.client.next()
        XCTAssertEqual(
            command.operation,
            .correct(
                expected: log, start: "2024-12-30T08:45:00.000Z",
                end: log.end, at: "2025-01-01T00:00:00.000Z"))
        fixture.worklogCorrection.cancel()
        fixture.worklogCorrection.setEnd(fixture.clock.now)
        XCTAssertTrue(fixture.worklogCorrection.isPresented)
        XCTAssertEqual(fixture.worklogCorrection.end, parseTimestamp(log.end))
        let corrected = WorklogItem(
            id: log.id, taskId: log.taskId,
            start: "2024-12-30T08:45:00.000000Z", end: log.end)
        command.corrected(worklog: corrected, resources: resources)
        let history = try await fixture.client.next()
        XCTAssertEqual(history.operation, .history(task: log.taskId, cursor: nil))
        XCTAssertEqual(fixture.features.worklogHistory.worklogs, [log])
        history.succeed(HistoryPage(worklogs: [corrected], nextCursor: nil, reset: false))
        try await fixture.settled()
        XCTAssertFalse(fixture.worklogCorrection.isPresented)
        XCTAssertEqual(fixture.features.worklogHistory.worklogs, [corrected])
        XCTAssertNil(fixture.features.worklogHistory.nextCursor)
        XCTAssertEqual(
            Array(fixture.client.operations.suffix(3)),
            [
                command.operation, .refresh(fixture.features.connection.settings),
                .history(task: log.taskId, cursor: nil),
            ])
    }

    @MainActor
    func testReturningToOriginalMinuteKeepsExactOriginalStringsAndDisablesSave() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        let log = try await openCompleted(fixture)
        fixture.worklogCorrection.setStart(parseTimestamp("2024-12-30T08:00:00.000Z")!)
        fixture.worklogCorrection.setStart(parseTimestamp(log.start)!)
        fixture.worklogCorrection.setEnd(parseTimestamp(log.end)!)
        XCTAssertFalse(fixture.worklogCorrection.canSubmit)
        XCTAssertEqual(fixture.worklogCorrection.start, parseTimestamp(log.start))
        XCTAssertEqual(fixture.worklogCorrection.end, parseTimestamp(log.end))
        let operations = fixture.client.operations.count
        fixture.worklogCorrection.submit()
        fixture.worklogCorrection.cancel()
        XCTAssertEqual(fixture.client.operations.count, operations)
        XCTAssertFalse(fixture.worklogCorrection.isPresented)
    }

    @MainActor
    func testRunningEditChangesOnlyStartAndReanchorsElapsedTime() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        let initial = TaskListResources(tasks: [firstTask], active: activeWorklog)
        try await fixture.start(initial)
        fixture.worklogCorrection.open(worklog: activeWorklog)
        fixture.worklogCorrection.setEnd(fixture.clock.now)
        XCTAssertNil(fixture.worklogCorrection.end)
        fixture.worklogCorrection.setStart(parseTimestamp("2024-12-31T23:58:00.000Z")!)
        fixture.worklogCorrection.submit()
        let command = try await fixture.client.next()
        XCTAssertEqual(
            command.operation,
            .correct(
                expected: activeWorklog, start: "2024-12-31T23:58:00.000Z",
                end: nil, at: "2025-01-01T00:00:00.000Z"))
        let corrected = WorklogItem(
            id: activeWorklog.id, taskId: firstTask.id,
            start: "2024-12-31T23:58:00.000000Z", end: nil)
        command.corrected(worklog: corrected, resources: TaskListResources(tasks: [firstTask], active: corrected))
        try await fixture.waitUntil("the corrected timer") { fixture.features.tracking.active == corrected }
        XCTAssertEqual(fixture.features.tracking.elapsed(), 120)
        XCTAssertFalse(fixture.worklogCorrection.isPresented)
    }

    @MainActor
    func testSwitchingTasksShowsTheEndKeepsTheStartDraftAndSavesAgainstTheStoppedWorklog() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        try await fixture.start(TaskListResources(tasks: [firstTask, secondTask], active: activeWorklog))
        fixture.worklogCorrection.open(worklog: activeWorklog)
        fixture.worklogCorrection.setStart(try XCTUnwrap(parseTimestamp("2024-12-31T23:50:00.000Z")))

        fixture.features.tracking.startTracking(taskID: secondTask.id)
        let start = try await fixture.client.next()
        let end = "2025-01-01T00:00:00.000000Z"
        let started = WorklogItem(id: "started-log", taskId: secondTask.id, start: end, end: nil)
        // Another client changed the start as well. The server has to refuse the save, so the dialog keeps its own.
        let stopped = WorklogItem(
            id: activeWorklog.id, taskId: activeWorklog.taskId, start: "2024-12-31T23:55:00.000000Z", end: end)
        start.succeed(TaskListResources(tasks: [firstTask, secondTask], active: started), stopped: stopped)
        try await fixture.waitUntil("the end in the dialog") { fixture.worklogCorrection.end == parseTimestamp(end) }
        XCTAssertEqual(fixture.worklogCorrection.start, parseTimestamp("2024-12-31T23:50:00.000Z"))
        XCTAssertEqual(fixture.worklogCorrection.durationSeconds, 600)

        fixture.worklogCorrection.submit()
        var command = try await fixture.client.next()
        while case .history = command.operation { command = try await fixture.client.next() }
        XCTAssertEqual(
            command.operation,
            .correct(
                expected: WorklogItem(
                    id: activeWorklog.id, taskId: activeWorklog.taskId, start: activeWorklog.start, end: end),
                start: "2024-12-31T23:50:00.000Z", end: end, at: "2025-01-01T00:00:00.000Z"))
    }

    @MainActor
    func testTheScreenLockPauseShowsTheEndInTheOpenDialog() async throws {
        let fixture = Fixture(pauseOnScreenLock: true)
        defer { fixture.cleanup() }
        try await fixture.start(TaskListResources(tasks: [firstTask], active: activeWorklog))
        fixture.worklogCorrection.open(worklog: activeWorklog)
        fixture.trackingAutomation.setScreenLocked(true, at: fixture.clock.now)
        let pause = try await fixture.client.next()
        let end = "2025-01-01T00:00:00.000000Z"
        pause.paused(
            TaskListResources(tasks: [firstTask], active: nil),
            stopped: WorklogItem(
                id: activeWorklog.id, taskId: activeWorklog.taskId, start: activeWorklog.start, end: end))
        try await fixture.waitUntil("the end in the dialog") { fixture.worklogCorrection.end == parseTimestamp(end) }
    }

    @MainActor
    func testAStoppedWorklogChangesOnlyTheOpenDialogThatShowsIt() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        try await fixture.start(TaskListResources(tasks: [firstTask], active: activeWorklog))
        let stopped = WorklogItem(
            id: activeWorklog.id, taskId: activeWorklog.taskId, start: activeWorklog.start,
            end: "2025-01-01T00:00:00.000000Z")
        fixture.worklogCorrection.open(worklog: preciseLog)
        fixture.worklogCorrection.acceptStopped(stopped)
        XCTAssertEqual(fixture.worklogCorrection.original, preciseLog)

        fixture.worklogCorrection.cancel()
        fixture.worklogCorrection.open(worklog: activeWorklog)
        fixture.worklogCorrection.cancel()
        fixture.worklogCorrection.acceptStopped(stopped)
        XCTAssertEqual(fixture.worklogCorrection.original, activeWorklog, "The content stays during the dismissal.")
    }

    /// A preview answer that reports `problem` with `message`, as the Rust core does.
    @MainActor
    private func problem(_ problem: String, _ message: String) -> @MainActor (WorklogCorrectionPreviewRequest) -> String
    {
        { request in
            FakeWorklogRules.answer(
                WorklogCorrectionPreview(
                    start: request.start?.at ?? request.originalStart, end: request.end?.at ?? request.originalEnd,
                    durationSeconds: 0, problem: problem, message: message))
        }
    }

    @MainActor
    func testPreviewProblemsStayOpenWithDraftAndMakeNoRequest() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        let log = try await openCompleted(fixture)
        let operations = fixture.client.operations.count
        fixture.rules.previewAnswer = problem("endBeforeStart", "End must be after Start.")
        let draft = try XCTUnwrap(parseTimestamp("2024-12-30T11:00:00.000Z"))
        fixture.worklogCorrection.setStart(draft)
        fixture.worklogCorrection.submit()
        XCTAssertEqual(fixture.worklogCorrection.error, "End must be after Start.")
        XCTAssertTrue(fixture.worklogCorrection.isPresented)
        XCTAssertTrue(fixture.worklogCorrection.canEdit)
        XCTAssertFalse(fixture.worklogCorrection.isSubmitting)
        XCTAssertEqual(fixture.worklogCorrection.original, log)
        XCTAssertEqual(fixture.worklogCorrection.start, draft)
        XCTAssertEqual(fixture.client.operations.count, operations)
        fixture.worklogCorrection.setStart(try XCTUnwrap(parseTimestamp("2024-12-30T08:00:00.000Z")))
        XCTAssertNil(fixture.worklogCorrection.error, "An edit clears the problem until the next save.")
    }

    @MainActor
    func testPreviewChecksChangedMinutesAtSaveTimeAndKeepsUnchangedTimes() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        let log = try await openCompleted(fixture, timezone: TimeZone(identifier: "Europe/Berlin")!)
        fixture.worklogCorrection.setStart(try XCTUnwrap(parseTimestamp("2024-12-30T08:45:59.999Z")))
        fixture.advanceClock(by: 30)
        fixture.worklogCorrection.submit()
        _ = try await fixture.client.next()
        XCTAssertEqual(
            fixture.rules.previewRequests.last,
            WorklogCorrectionPreviewRequest(
                originalStart: log.start, originalEnd: log.end, start: .init(at: "2024-12-30T08:45:00.000Z"),
                end: nil, timeZone: "Europe/Berlin", now: "2025-01-01T00:00:30.000Z"))
    }

    @MainActor
    func testSaveSendsTheCanonicalTimesFromThePreview() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        let log = try await openCompleted(fixture)
        fixture.rules.previewAnswer = { _ in
            FakeWorklogRules.answer(
                WorklogCorrectionPreview(
                    start: "2024-12-30T08:45:00.000000Z", end: "2024-12-30T10:00:45.654321Z", durationSeconds: 4545,
                    problem: nil, message: nil))
        }
        fixture.worklogCorrection.setStart(try XCTUnwrap(parseTimestamp("2024-12-30T08:45:00.000Z")))
        fixture.worklogCorrection.submit()
        let command = try await fixture.client.next()
        XCTAssertEqual(
            command.operation,
            .correct(
                expected: log, start: "2024-12-30T08:45:00.000000Z", end: "2024-12-30T10:00:45.654321Z",
                at: "2025-01-01T00:00:00.000Z"))
    }

    @MainActor
    func testUnreadablePreviewShowsTheBridgeErrorAndMakesNoRequest() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        _ = try await openCompleted(fixture)
        let operations = fixture.client.operations.count
        fixture.worklogCorrection.setStart(try XCTUnwrap(parseTimestamp("2024-12-30T08:00:00.000Z")))
        fixture.rules.previewAnswer = { _ in #"{"error":"Invalid time zone","kind":"general"}"# }
        fixture.worklogCorrection.submit()
        XCTAssertEqual(fixture.worklogCorrection.error, "Invalid time zone")
        fixture.rules.previewAnswer = { _ in "not json" }
        fixture.worklogCorrection.submit()
        XCTAssertTrue(
            fixture.worklogCorrection.error?.hasPrefix("The tracker bridge returned an invalid result:") == true)
        fixture.rules.previewAnswer = { _ in #"{"data":null}"# }
        fixture.worklogCorrection.submit()
        XCTAssertEqual(fixture.worklogCorrection.error, "The tracker bridge returned an empty result.")
        fixture.rules.previewAnswer = { _ in
            FakeWorklogRules.answer(
                WorklogCorrectionPreview(start: nil, end: nil, durationSeconds: nil, problem: nil, message: nil))
        }
        fixture.worklogCorrection.submit()
        XCTAssertEqual(fixture.worklogCorrection.error, "The times can't be read.")
        XCTAssertTrue(fixture.worklogCorrection.isPresented)
        XCTAssertEqual(fixture.client.operations.count, operations)
    }

    @MainActor
    func testDurationComesFromThePreviewOfTheDraft() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        _ = try await openCompleted(fixture)
        XCTAssertEqual(fixture.worklogCorrection.durationSeconds, 3633, "The fake answers the whole seconds sent.")
        fixture.rules.previewAnswer = { request in
            FakeWorklogRules.answer(
                WorklogCorrectionPreview(
                    start: request.start?.at, end: request.originalEnd, durationSeconds: 4500, problem: nil,
                    message: nil))
        }
        fixture.worklogCorrection.setStart(try XCTUnwrap(parseTimestamp("2024-12-30T08:45:00.000Z")))
        XCTAssertEqual(fixture.worklogCorrection.durationSeconds, 4500)
        fixture.rules.previewAnswer = problem("zeroDuration", "End must be after Start.")
        fixture.worklogCorrection.setEnd(try XCTUnwrap(parseTimestamp("2024-12-30T08:45:00.000Z")))
        XCTAssertNil(fixture.worklogCorrection.durationSeconds, "A draft without a positive duration has none.")
        XCTAssertNil(fixture.worklogCorrection.error, "The problem shows only when the user saves.")
    }

    @MainActor
    func testRunningWorklogHasNoPreviewDuration() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        try await fixture.start(TaskListResources(tasks: [firstTask], active: activeWorklog))
        fixture.worklogCorrection.open(worklog: activeWorklog)
        XCTAssertTrue(fixture.worklogCorrection.isPresented)
        XCTAssertNil(fixture.worklogCorrection.durationSeconds, "The sheet ticks a running worklog on its own.")
        XCTAssertEqual(fixture.rules.previewRequests, [])
    }

    @MainActor
    func testSubmitIsDisabledWhileSubmittingAndTrackingStaysUsable() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        let log = try await openCompleted(fixture)
        let draft = try XCTUnwrap(parseTimestamp("2024-12-30T08:00:00.000Z"))
        fixture.worklogCorrection.setStart(draft)
        fixture.worklogCorrection.submit()
        let command = try await fixture.client.next()
        XCTAssertTrue(fixture.worklogCorrection.isSubmitting)
        XCTAssertFalse(fixture.worklogCorrection.canSubmit)
        XCTAssertFalse(fixture.worklogCorrection.canEdit)
        fixture.worklogCorrection.submit()
        fixture.worklogCorrection.setStart(try XCTUnwrap(parseTimestamp("2024-12-30T07:00:00.000Z")))
        fixture.worklogCorrection.cancel()
        XCTAssertTrue(fixture.worklogCorrection.isPresented)
        XCTAssertEqual(fixture.worklogCorrection.start, draft)
        // The open dialog blocks the other dialogs, but tracking stays usable.
        XCTAssertFalse(fixture.features.presentationGate.canPresent)
        XCTAssertTrue(fixture.trackingAvailability.canStart(taskID: secondTask.id))
        fixture.taskCreation.open()
        XCTAssertFalse(fixture.taskCreation.isPresented)

        let corrected = WorklogItem(
            id: log.id, taskId: log.taskId, start: "2024-12-30T08:00:00.000000Z", end: log.end)
        command.corrected(worklog: corrected, resources: resources)
        try await finishHistory(fixture, rows: [corrected])
        XCTAssertFalse(fixture.worklogCorrection.isPresented)
        XCTAssertEqual(corrections(fixture), 1)
        XCTAssertTrue(fixture.features.presentationGate.canPresent)
    }

    @MainActor
    func testFailureShowsServerMessageKeepsDraftReloadsAndResubmitUsesNewTimestamp() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        let log = try await openCompleted(fixture)
        let draft = try XCTUnwrap(parseTimestamp("2024-12-30T08:00:00.000Z"))
        fixture.worklogCorrection.setStart(draft)
        fixture.worklogCorrection.submit()
        let command = try await fixture.client.next()
        command.fail(BridgeFailure(message: "The worklog changed on another client.", kind: "worklog_changed"))
        let reload = try await fixture.client.next()
        XCTAssertEqual(reload.operation, .refresh(fixture.features.connection.settings))
        XCTAssertFalse(fixture.worklogCorrection.isSubmitting)
        XCTAssertEqual(fixture.worklogCorrection.error, "The worklog changed on another client.")
        reload.succeed(resources)
        let changed = WorklogItem(
            id: log.id, taskId: log.taskId, start: log.start, end: "2024-12-30T10:30:00.000000Z")
        try await finishHistory(fixture, rows: [changed])

        XCTAssertEqual(fixture.features.worklogHistory.worklogs, [changed])
        XCTAssertTrue(fixture.worklogCorrection.isPresented)
        XCTAssertEqual(fixture.worklogCorrection.original, log)
        XCTAssertEqual(fixture.worklogCorrection.start, draft)
        XCTAssertEqual(fixture.worklogCorrection.end, parseTimestamp(log.end))
        XCTAssertEqual(fixture.worklogCorrection.error, "The worklog changed on another client.")
        XCTAssertTrue(fixture.worklogCorrection.canEdit)
        XCTAssertTrue(fixture.worklogCorrection.canSubmit)
        XCTAssertFalse(fixture.features.connection.stale)

        fixture.clock.now.addTimeInterval(90)
        fixture.worklogCorrection.submit()
        XCTAssertNil(fixture.worklogCorrection.error)
        let retry = try await fixture.client.next()
        XCTAssertEqual(
            retry.operation,
            .correct(
                expected: log, start: "2024-12-30T08:00:00.000Z",
                end: log.end, at: "2025-01-01T00:01:30.000Z"))
        XCTAssertEqual(corrections(fixture), 2)
    }

    @MainActor
    func testUnavailableAndProtocolWriteFailuresKeepTheDraftEditable() async throws {
        for kind in ["unavailable", "protocol"] {
            let fixture = Fixture()
            defer { fixture.cleanup() }
            let log = try await openCompleted(fixture)
            let draft = try XCTUnwrap(parseTimestamp("2024-12-30T08:00:00.000000Z"))
            fixture.worklogCorrection.setStart(draft)
            fixture.worklogCorrection.submit()
            let command = try await fixture.client.next()
            command.fail(BridgeFailure(message: "Correction response unavailable", kind: kind))
            let reload = try await fixture.client.next()
            XCTAssertEqual(reload.operation, .refresh(fixture.features.connection.settings), kind)
            reload.succeed(resources)
            try await finishHistory(fixture, rows: [log])

            XCTAssertTrue(fixture.worklogCorrection.canEdit, kind)
            XCTAssertTrue(fixture.worklogCorrection.canSubmit, kind)
            XCTAssertEqual(fixture.worklogCorrection.start, draft, kind)
            XCTAssertEqual(fixture.worklogCorrection.error, "Correction response unavailable", kind)
        }
    }

    @MainActor
    func testUncertainFailureAsksTheUserToCheckTheReloadedData() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        let log = try await openCompleted(fixture)
        fixture.worklogCorrection.setStart(parseTimestamp("2024-12-30T08:00:00.000Z")!)
        fixture.worklogCorrection.submit()
        let command = try await fixture.client.next()
        command.fail(BridgeFailure(message: "Response lost", uncertain: true))
        let reload = try await fixture.client.next()
        XCTAssertEqual(reload.operation, .refresh(fixture.features.connection.settings))
        reload.succeed(resources)
        let corrected = WorklogItem(id: log.id, taskId: log.taskId, start: "2024-12-30T08:00:00.000000Z", end: log.end)
        try await finishHistory(fixture, rows: [corrected])

        XCTAssertEqual(fixture.features.worklogHistory.worklogs, [corrected])
        XCTAssertTrue(fixture.worklogCorrection.isPresented)
        XCTAssertTrue(fixture.worklogCorrection.canEdit)
        XCTAssertEqual(
            fixture.worklogCorrection.error,
            "Could not confirm the change. Check the reloaded data before trying again. Response lost")
        XCTAssertTrue(fixture.worklogCorrection.canSubmit)
        XCTAssertFalse(fixture.features.connection.stale)
        XCTAssertEqual(corrections(fixture), 1)
    }

    @MainActor
    func testFailedReloadAfterRejectedCorrectionKeepsDraftAndMarksConnectionStale() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        _ = try await openCompleted(fixture)
        let draft = try XCTUnwrap(parseTimestamp("2024-12-30T08:00:00.000Z"))
        fixture.worklogCorrection.setStart(draft)
        fixture.worklogCorrection.submit()
        let command = try await fixture.client.next()
        command.fail(BridgeFailure(message: "Overlap", kind: "worklog_overlap"))
        let reload = try await fixture.client.next()
        reload.fail(BridgeFailure(message: "Server offline", kind: "unavailable"))
        let history = try await fixture.client.next()
        XCTAssertEqual(history.operation, .history(task: firstTask.id, cursor: nil))
        history.fail(BridgeFailure(message: "Server offline", kind: "unavailable"))
        try await fixture.settled()

        XCTAssertTrue(fixture.features.connection.stale)
        XCTAssertEqual(fixture.features.connection.failure, "Server offline")
        XCTAssertEqual(fixture.worklogCorrection.error, "Overlap")
        XCTAssertEqual(fixture.worklogCorrection.start, draft)
        XCTAssertTrue(fixture.worklogCorrection.canSubmit)
    }

    @MainActor
    func testOpeningWhileTheEditorIsPresentedKeepsTheDraft() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        try await fixture.start(TaskListResources(tasks: [firstTask, secondTask], active: activeWorklog))
        fixture.features.worklogHistory.reload()
        let history = try await fixture.client.next()
        history.succeed(HistoryPage(worklogs: [preciseLog], nextCursor: nil, reset: false))
        try await fixture.settled()
        fixture.worklogCorrection.open(worklog: preciseLog)
        let draft = try XCTUnwrap(parseTimestamp("2024-12-30T08:00:00.000Z"))
        fixture.worklogCorrection.setStart(draft)

        fixture.worklogCorrection.open(worklog: activeWorklog)
        fixture.worklogCorrection.open(worklog: preciseLog)

        XCTAssertEqual(fixture.worklogCorrection.original, preciseLog)
        XCTAssertEqual(fixture.worklogCorrection.start, draft)
        XCTAssertTrue(fixture.worklogCorrection.canSubmit)
    }

    @MainActor
    func testHistoryReloadDoesNotChangeTheOpenDraft() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        let log = try await openCompleted(fixture)
        let draft = try XCTUnwrap(parseTimestamp("2024-12-30T08:00:00.000Z"))
        fixture.worklogCorrection.setStart(draft)
        fixture.features.worklogHistory.reload()
        let changed = WorklogItem(
            id: log.id, taskId: log.taskId, start: log.start, end: "2024-12-30T10:30:00.000000Z")
        let history = try await fixture.client.next()
        history.succeed(HistoryPage(worklogs: [changed], nextCursor: nil, reset: false))
        try await fixture.settled()

        XCTAssertEqual(fixture.features.worklogHistory.worklogs, [changed])
        XCTAssertEqual(fixture.worklogCorrection.original, log)
        XCTAssertEqual(fixture.worklogCorrection.start, draft)
        XCTAssertEqual(fixture.worklogCorrection.end, parseTimestamp(log.end))
        XCTAssertNil(fixture.worklogCorrection.error)
        XCTAssertTrue(fixture.worklogCorrection.canSubmit)
    }

    @MainActor
    func testInvalidSubmissionShowsItsValidationErrorInTheSheet() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        _ = try await openCompleted(fixture)
        fixture.rules.previewAnswer = problem("startInFuture", "Start must not be in the future.")
        fixture.worklogCorrection.setStart(fixture.clock.now.addingTimeInterval(60))
        let sheet = ObservationProbe { ViewReads.worklogCorrection(fixture.features) }
        let requests = fixture.client.operations.count

        fixture.worklogCorrection.submit()

        XCTAssertTrue(sheet.consume())
        XCTAssertEqual(fixture.worklogCorrection.error, "Start must not be in the future.")
        XCTAssertEqual(fixture.client.operations.count, requests)
    }

    @MainActor
    func testDraftEditRedrawsTheSheetWithoutRedrawingContent() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        _ = try await openCompleted(fixture)
        let sheet = ObservationProbe { ViewReads.worklogCorrection(fixture.features) }
        let content = ObservationProbe { ViewReads.content(fixture.features) }
        fixture.worklogCorrection.setStart(parseTimestamp("2024-12-30T08:00:00.000Z")!)
        XCTAssertTrue(sheet.consume())
        XCTAssertFalse(content.consume())
    }

    @MainActor
    func testMinutePrecisionUsesFrozenLocalTimezoneForHistoricalSecondOffsets() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        let timezone = TimeZone(identifier: "Europe/Paris")!
        let log = WorklogItem(
            id: "historical-log", taskId: firstTask.id,
            start: "1900-01-01T09:00:12.123456Z", end: "1900-01-01T11:00:45.654321Z")
        _ = try await openCompleted(fixture, worklog: log, timezone: timezone)
        XCTAssertEqual(fixture.worklogCorrection.timezone.identifier, timezone.identifier)
        fixture.worklogCorrection.setStart(parseTimestamp("1900-01-01T10:00:00.000Z")!)

        fixture.worklogCorrection.submit()

        let command = try await fixture.client.next()
        XCTAssertEqual(
            command.operation,
            .correct(
                expected: log, start: "1900-01-01T09:59:39.000Z",
                end: log.end, at: "2025-01-01T00:00:00.000Z"))
    }

    @MainActor
    func testFailedHistoryReloadAfterCorrectionKeepsShownRowsAndMarksHistoryUnavailable() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        let log = try await openCompleted(fixture)
        fixture.worklogCorrection.setStart(parseTimestamp("2024-12-30T08:00:00.000Z")!)
        fixture.worklogCorrection.submit()
        let command = try await fixture.client.next()
        let corrected = WorklogItem(id: log.id, taskId: log.taskId, start: "2024-12-30T08:00:00.000000Z", end: log.end)
        command.corrected(worklog: corrected, resources: resources)
        let history = try await fixture.client.next()
        XCTAssertEqual(fixture.features.worklogHistory.worklogs, [log])
        XCTAssertTrue(fixture.features.worklogHistory.isLoading)
        history.fail(BridgeFailure(message: "History unavailable"))
        try await fixture.settled()
        XCTAssertEqual(fixture.features.worklogHistory.worklogs, [log])
        XCTAssertTrue(fixture.features.worklogHistory.unavailable)
        XCTAssertFalse(fixture.features.worklogHistory.isLoading)
        XCTAssertFalse(fixture.worklogCorrection.isPresented)
    }

    @MainActor
    func testCorrectionReloadsTheHistoryOfTheTaskSelectedAfterOpening() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        let log = try await openCompleted(fixture)
        fixture.features.navigation.showTask(id: secondTask.id)
        let other = WorklogItem(
            id: "other-log", taskId: secondTask.id,
            start: log.start, end: log.end)
        let selectedHistory = try await fixture.client.next()
        selectedHistory.succeed(HistoryPage(worklogs: [other], nextCursor: "other-older", reset: false))
        try await fixture.settled()
        fixture.worklogCorrection.setStart(parseTimestamp("2024-12-30T08:00:00.000Z")!)
        fixture.worklogCorrection.submit()
        let command = try await fixture.client.next()
        XCTAssertEqual(
            command.operation,
            .correct(
                expected: log, start: "2024-12-30T08:00:00.000Z",
                end: log.end, at: "2025-01-01T00:00:00.000Z"))
        let corrected = WorklogItem(
            id: log.id, taskId: log.taskId,
            start: "2024-12-30T08:00:00.000000Z", end: log.end)
        command.corrected(worklog: corrected, resources: resources)
        let reload = try await fixture.client.next()
        XCTAssertEqual(reload.operation, .history(task: secondTask.id, cursor: nil))
        XCTAssertEqual(fixture.features.taskCatalog.selectedTaskID, secondTask.id)
        XCTAssertEqual(fixture.features.worklogHistory.worklogs, [other])
        XCTAssertEqual(fixture.features.worklogHistory.nextCursor, "other-older")
        reload.succeed(HistoryPage(worklogs: [other], nextCursor: nil, reset: false))
        try await fixture.settled()
        XCTAssertEqual(fixture.features.worklogHistory.worklogs, [other])
        XCTAssertEqual(
            Array(fixture.client.operations.suffix(4)),
            [
                .history(task: secondTask.id, cursor: nil), command.operation,
                .refresh(fixture.features.connection.settings),
                .history(task: secondTask.id, cursor: nil),
            ])
    }

    @MainActor
    func testAChosenMinuteShowsAndSavesTheNeighborsHiddenSeconds() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        let log = try await openCompleted(fixture)
        fixture.client.gapAnswer = { start, end in
            WorklogGapTimes(start: start.map { _ in "2024-12-30T08:45:45.000000Z" }, end: end)
        }
        let chosen = try XCTUnwrap(parseTimestamp("2024-12-30T08:45:00.000Z"))
        let stored = try XCTUnwrap(parseTimestamp("2024-12-30T08:45:45.000Z"))
        fixture.worklogCorrection.setStart(chosen)
        try await fixture.waitUntil("the stored start") { fixture.worklogCorrection.storedStart == stored }
        XCTAssertEqual(fixture.worklogCorrection.start, chosen, "The date field keeps the chosen minute.")
        XCTAssertEqual(fixture.worklogCorrection.storedEnd, parseTimestamp(log.end))
        XCTAssertEqual(fixture.worklogCorrection.durationSeconds, 4500)

        fixture.worklogCorrection.submit()
        let command = try await fixture.client.next()
        XCTAssertEqual(
            command.operation,
            .correct(
                expected: log, start: "2024-12-30T08:45:45.000000Z", end: log.end, at: "2025-01-01T00:00:00.000Z"))
    }

    @MainActor
    func testAnAnswerForAnOlderDraftIsDropped() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        let log = try await openCompleted(fixture)
        var answers = 0
        fixture.client.gapAnswer = { start, _ in
            answers += 1
            return WorklogGapTimes(start: start, end: "2024-12-30T10:30:45.000000Z")
        }
        fixture.worklogCorrection.setEnd(try XCTUnwrap(parseTimestamp("2024-12-30T10:30:00.000Z")))
        // Back in the original minute, nothing is changed and no newer read replaces the first one.
        fixture.worklogCorrection.setEnd(try XCTUnwrap(parseTimestamp(log.end)))
        try await fixture.waitUntil("the late answer") { answers == 1 }
        try await fixture.settled()
        XCTAssertEqual(fixture.worklogCorrection.storedEnd, parseTimestamp(log.end))

        let chosen = try XCTUnwrap(parseTimestamp("2024-12-30T10:30:00.000Z"))
        fixture.worklogCorrection.setEnd(chosen)
        try await fixture.waitUntil("the stored end") { fixture.worklogCorrection.storedEnd != chosen }
        XCTAssertEqual(fixture.worklogCorrection.storedEnd, parseTimestamp("2024-12-30T10:30:45.000Z"))
        XCTAssertEqual(fixture.rules.previewRequests.last?.end?.at, "2024-12-30T10:30:45.000000Z")
    }

    @MainActor
    func testSaveSendsTheChosenMinuteWhenTheNeighborsCannotBeRead() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        let log = try await openCompleted(fixture)
        fixture.client.gapAnswer = { _, _ in throw BridgeFailure(message: "offline") }
        fixture.worklogCorrection.setStart(try XCTUnwrap(parseTimestamp("2024-12-30T08:45:00.000Z")))
        fixture.worklogCorrection.submit()
        let command = try await fixture.client.next()
        XCTAssertEqual(
            command.operation,
            .correct(expected: log, start: "2024-12-30T08:45:00.000Z", end: log.end, at: "2025-01-01T00:00:00.000Z"))
    }

    @MainActor
    func testSaveReadsTheNeighborsWhenThePreviewHasNoAnswer() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        let log = try await openCompleted(fixture)
        var reads = 0
        fixture.client.gapAnswer = { _, end in
            reads += 1
            if reads == 1 { throw BridgeFailure(message: "offline") }
            return WorklogGapTimes(start: "2024-12-30T08:45:45.000000Z", end: end)
        }
        fixture.worklogCorrection.setStart(try XCTUnwrap(parseTimestamp("2024-12-30T08:45:00.000Z")))
        try await fixture.waitUntil("the preview's failed read") { reads == 1 }
        fixture.worklogCorrection.submit()
        let command = try await fixture.client.next()
        XCTAssertEqual(
            command.operation,
            .correct(
                expected: log, start: "2024-12-30T08:45:45.000000Z", end: log.end, at: "2025-01-01T00:00:00.000Z"))
    }

    @MainActor
    func testATimeWithoutDurationAfterClosingTheGapStaysOpen() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        _ = try await openCompleted(fixture)
        fixture.client.gapAnswer = { _, end in WorklogGapTimes(start: "closed", end: end) }
        let refuse = problem("endBeforeStart", "End must be after Start.")
        fixture.rules.previewAnswer = { request in
            request.start?.at == "closed"
                ? refuse(request)
                : FakeWorklogRules.answer(
                    WorklogCorrectionPreview(
                        start: request.start?.at, end: request.originalEnd, durationSeconds: 60, problem: nil,
                        message: nil))
        }
        fixture.worklogCorrection.setStart(try XCTUnwrap(parseTimestamp("2024-12-30T10:00:00.000Z")))
        let operations = fixture.client.operations.count
        fixture.worklogCorrection.submit()
        try await fixture.waitUntil("the refusal") { !fixture.worklogCorrection.isSubmitting }
        XCTAssertEqual(fixture.worklogCorrection.error, "End must be after Start.")
        XCTAssertTrue(fixture.worklogCorrection.isPresented)
        XCTAssertEqual(fixture.client.operations.count, operations)
    }
}
