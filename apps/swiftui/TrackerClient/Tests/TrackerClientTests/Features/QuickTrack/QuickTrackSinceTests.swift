import XCTest
@testable import TrackerClient

private let utc: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC")!
    return calendar
}()

/// `text` as an instant, such as "2024-12-31T23:45:00.000Z".
@MainActor
private func date(_ text: String) -> Date { parseTimestamp(text)! }

/// The core's answer: `suggestions` as `at` and minutes ago, oldest first.
@MainActor
private func answer(
    _ suggestions: [(String, Int)], preselected: Int? = nil, typedAt: String? = nil,
    message: String? = nil
) -> String {
    FakeWorklogRules.answer(
        SwitchTimes(
            suggestions: suggestions.map { SwitchTimes.Suggestion(at: $0.0, minutesAgo: $0.1) },
            preselected: preselected, typedAt: typedAt, message: message))
}

/// Quarter hours from 23:00 to the fake clock's midnight, with midnight preselected, as the core suggests them for a
/// worklog that started at 22:50.
private let quarterHours = [
    ("2024-12-31T23:00:00.000000Z", 60), ("2024-12-31T23:15:00.000000Z", 45), ("2024-12-31T23:30:00.000000Z", 30),
    ("2024-12-31T23:45:00.000000Z", 15), ("2025-01-01T00:00:00.000000Z", 0),
]

final class QuickTrackSinceTests: XCTestCase {
    /// A worklog of the first task that started at 22:50 UTC, 70 minutes before the fake clock's midnight.
    private let running = WorklogItem(
        id: "worklog-running", taskId: firstTask.id, start: "2024-12-31T22:50:00.000Z", end: nil)

    /// Opens Quick Track with the second task highlighted. The core answers with `quarterHours`, and with the instant
    /// 20 minutes ago for a typed `-20`.
    @MainActor
    private func opened(
        active: WorklogItem?, interval: (any SwitchTimeIntervalRepository)? = nil
    ) async throws -> Fixture {
        let fixture = Fixture(calendar: utc, switchTimeInterval: interval)
        fixture.rules.switchTimesAnswer = { request in
            switch request.typed {
            case nil: answer(quarterHours, preselected: 4)
            case "-20": answer(quarterHours, preselected: 4, typedAt: "2024-12-31T23:40:00.000000Z")
            default:
                answer(
                    quarterHours, preselected: 4,
                    message: "First task started at 22:50. Pick a later time.")
            }
        }
        fixture.sync.setWindowVisible(true)
        try await fixture.start(TaskListResources(tasks: [firstTask, secondTask], active: active))
        let store = fixture.features.quickTrack
        store.open()
        let search = try await fixture.client.next()
        try await fixture.update("the search result") {
            search.found([secondTask.id])
        } until: {
            !store.isSearching
        }
        store.moveHighlight(down: true)
        XCTAssertEqual(store.content.highlight, .task(secondTask.id))
        return fixture
    }

    /// Opens the step for the highlighted second task, which has no worklogs.
    @MainActor
    private func pickTime(_ fixture: Fixture) async throws {
        XCTAssertTrue(fixture.features.quickTrack.beginSince())
        try await answerHistory(fixture, latestEnd: nil)
    }

    /// Answers the step's read of the second task's worklogs, the latest of which ended at `latestEnd`.
    @MainActor
    private func answerHistory(_ fixture: Fixture, latestEnd: String?) async throws {
        let history = try await fixture.client.next()
        XCTAssertEqual(history.operation, .history(task: secondTask.id, cursor: nil))
        let latest = latestEnd.map {
            WorklogItem(id: "worklog-latest", taskId: secondTask.id, start: "2024-12-31T22:00:00.000Z", end: $0)
        }
        try await fixture.update("the task's latest worklog") {
            history.succeed(HistoryPage(worklogs: [latest].compactMap { $0 }, nextCursor: nil, reset: false))
        }
    }

    @MainActor
    func testTabOpensTheStepWithTheCoresSuggestionsAndAPreview() async throws {
        let fixture = try await opened(active: running)
        defer { fixture.cleanup() }
        let store = fixture.features.quickTrack
        XCTAssertTrue(fixture.rules.switchTimesRequests.isEmpty, "The list asks the core nothing.")
        XCTAssertTrue(store.beginSince())
        XCTAssertFalse(store.beginSince(), "The step already shows.")
        let since = try XCTUnwrap(store.content.since)
        XCTAssertEqual(
            fixture.rules.switchTimesRequests.last,
            SwitchTimesRequest(
                runningStart: running.start, runningTaskName: firstTask.name, taskName: secondTask.name, taskEnd: nil,
                now: "2025-01-01T00:00:00.000Z",
                timeZone: utc.timeZone.identifier, intervalMinutes: 15, typed: nil))
        XCTAssertEqual(since.task, secondTask)
        XCTAssertEqual(since.options.map(\.time), ["23:00", "23:15", "23:30", "23:45", "00:00"])
        XCTAssertEqual(since.options.map(\.ago), ["60m ago", "45m ago", "30m ago", "15m ago", "0m ago"])
        XCTAssertEqual(since.selected, 4)
        XCTAssertNil(since.problem)
        XCTAssertEqual(since.stopped?.name, firstTask.name)
        XCTAssertEqual(since.stopped?.span, "22:50–00:00")
        XCTAssertEqual(since.stopped?.seconds, 70 * 60)
        XCTAssertEqual(since.stopped?.duration, "1h 10m")
        XCTAssertEqual(since.runningTaskID, firstTask.id)
        XCTAssertEqual(since.runningName, firstTask.name)
        XCTAssertEqual(since.chosenText, "00:00")
        XCTAssertEqual(since.started?.span, "00:00–now")
        XCTAssertEqual(since.started?.duration, "0m")
        XCTAssertEqual(store.fieldText, "")
    }

    @MainActor
    func testTheCoreIsAskedAgainOnlyWhenTheRequestChanges() async throws {
        let fixture = try await opened(active: running)
        defer { fixture.cleanup() }
        let store = fixture.features.quickTrack
        store.beginSince()
        _ = store.content
        fixture.clock.now = fixture.clock.now.addingTimeInterval(0.5)
        _ = store.content
        XCTAssertEqual(fixture.rules.switchTimesRequests.count, 1, "Redraws in the same second reuse the answer.")
        fixture.clock.now = fixture.clock.now.addingTimeInterval(0.5)
        _ = store.content
        XCTAssertEqual(fixture.rules.switchTimesRequests.map(\.now).last, "2025-01-01T00:00:01.000Z")
        XCTAssertEqual(fixture.rules.switchTimesRequests.count, 2)
    }

    @MainActor
    func testTheHighlightedSuggestionKeepsItsTimeWhenTheSuggestionsMove() async throws {
        let fixture = try await opened(active: running)
        defer { fixture.cleanup() }
        let store = fixture.features.quickTrack
        store.beginSince()
        store.moveSince(earlier: true)
        XCTAssertEqual(store.content.since?.chosen, date("2024-12-31T23:45:00.000Z"))
        // A minute later the core drops 23:00 and adds 00:15.
        fixture.rules.switchTimesAnswer = { _ in
            answer(Array(quarterHours.dropFirst()) + [("2025-01-01T00:15:00.000000Z", 0)], preselected: 3)
        }
        fixture.clock.now = fixture.clock.now.addingTimeInterval(15 * 60)
        XCTAssertEqual(store.content.since?.chosen, date("2024-12-31T23:45:00.000Z"))
        XCTAssertEqual(store.content.since?.selected, 2)
    }

    @MainActor
    func testAChosenTimeThatLeavesTheSuggestionsStaysChosen() async throws {
        let fixture = try await opened(active: running)
        defer { fixture.cleanup() }
        let store = fixture.features.quickTrack
        try await pickTime(fixture)
        for _ in 0..<4 { store.moveSince(earlier: true) }
        XCTAssertEqual(store.content.since?.chosen, date("2024-12-31T23:00:00.000Z"))
        // 15 minutes later the core drops 23:00 and adds 00:15.
        fixture.rules.switchTimesAnswer = { _ in
            answer(Array(quarterHours.dropFirst()) + [("2025-01-01T00:15:00.000000Z", 0)], preselected: 3)
        }
        fixture.clock.now = fixture.clock.now.addingTimeInterval(15 * 60)
        XCTAssertEqual(store.content.since?.chosen, date("2024-12-31T23:00:00.000Z"))
        XCTAssertNil(store.content.since?.selected, "No suggestion is highlighted.")
        XCTAssertTrue(store.moveSince(earlier: true))
        XCTAssertEqual(store.content.since?.chosen, date("2024-12-31T23:00:00.000Z"), "Nothing is earlier.")
        store.activate()
        let start = try await fixture.client.next()
        XCTAssertEqual(
            start.operation, .start(task: secondTask.id, expected: running.id, at: "2024-12-31T23:00:00.000Z"))
    }

    @MainActor
    func testFromAPushedOutTimeTheRightArrowMovesToTheOldestSuggestion() async throws {
        let fixture = try await opened(active: running)
        defer { fixture.cleanup() }
        let store = fixture.features.quickTrack
        store.beginSince()
        for _ in 0..<4 { store.moveSince(earlier: true) }
        fixture.rules.switchTimesAnswer = { _ in
            answer(Array(quarterHours.dropFirst()) + [("2025-01-01T00:15:00.000000Z", 0)], preselected: 3)
        }
        fixture.clock.now = fixture.clock.now.addingTimeInterval(15 * 60)
        XCTAssertTrue(store.moveSince(earlier: false))
        XCTAssertEqual(store.content.since?.selected, 0)
        XCTAssertEqual(store.content.since?.chosen, date("2024-12-31T23:15:00.000Z"))
    }

    @MainActor
    func testTheUntouchedPreselectionDoesntFollowANewOne() async throws {
        let fixture = try await opened(active: running)
        defer { fixture.cleanup() }
        let store = fixture.features.quickTrack
        store.beginSince()
        XCTAssertEqual(store.content.since?.chosen, date("2025-01-01T00:00:00.000Z"))
        // 15 minutes later the core preselects 00:15.
        fixture.rules.switchTimesAnswer = { _ in
            answer(Array(quarterHours.dropFirst()) + [("2025-01-01T00:15:00.000000Z", 0)], preselected: 4)
        }
        fixture.clock.now = fixture.clock.now.addingTimeInterval(15 * 60)
        XCTAssertEqual(store.content.since?.chosen, date("2025-01-01T00:00:00.000Z"))
        XCTAssertEqual(store.content.since?.selected, 3)
    }

    @MainActor
    func testTheFirstSuggestionAfterAnEmptyListIsPinned() async throws {
        let fixture = try await opened(active: running)
        defer { fixture.cleanup() }
        let store = fixture.features.quickTrack
        fixture.rules.switchTimesAnswer = { _ in answer([], message: "First task started less than 5 minutes ago.") }
        store.beginSince()
        XCTAssertNil(store.content.since?.chosen)
        // A second later the core suggests and preselects 23:45.
        fixture.rules.switchTimesAnswer = { _ in answer([("2024-12-31T23:45:00.000000Z", 15)], preselected: 0) }
        fixture.clock.now = fixture.clock.now.addingTimeInterval(1)
        XCTAssertEqual(store.content.since?.chosen, date("2024-12-31T23:45:00.000Z"))
        // Five minutes later it preselects a newer mark.
        fixture.rules.switchTimesAnswer = { _ in
            answer([("2024-12-31T23:45:00.000000Z", 20), ("2024-12-31T23:50:00.000000Z", 15)], preselected: 1)
        }
        fixture.clock.now = fixture.clock.now.addingTimeInterval(5 * 60)
        XCTAssertEqual(store.content.since?.chosen, date("2024-12-31T23:45:00.000Z"))
        XCTAssertEqual(store.content.since?.selected, 0)
    }

    @MainActor
    func testAPinnedSuggestionDoesntCarryOverToTheNextStep() async throws {
        let fixture = try await opened(active: running)
        defer { fixture.cleanup() }
        let store = fixture.features.quickTrack
        store.beginSince()
        XCTAssertEqual(store.content.since?.chosen, date("2025-01-01T00:00:00.000Z"))
        store.cancel()
        // A second later the core preselects 23:30.
        fixture.rules.switchTimesAnswer = { _ in answer(quarterHours, preselected: 2) }
        fixture.clock.now = fixture.clock.now.addingTimeInterval(1)
        store.beginSince()
        XCTAssertEqual(store.content.since?.chosen, date("2024-12-31T23:30:00.000Z"))
    }

    @MainActor
    func testAChosenTimeTheClockWentBackPastIsntUsed() async throws {
        let fixture = try await opened(active: running)
        defer { fixture.cleanup() }
        let store = fixture.features.quickTrack
        try await pickTime(fixture)
        XCTAssertEqual(store.content.since?.chosen, date("2025-01-01T00:00:00.000Z"))
        // The clock goes back a minute; the core no longer suggests midnight.
        fixture.rules.switchTimesAnswer = { _ in answer(Array(quarterHours.dropLast()), preselected: 2) }
        fixture.clock.now = fixture.clock.now.addingTimeInterval(-60)
        XCTAssertEqual(store.content.since?.chosen, date("2024-12-31T23:30:00.000Z"))
        store.activate()
        let start = try await fixture.client.next()
        XCTAssertEqual(
            start.operation, .start(task: secondTask.id, expected: running.id, at: "2024-12-31T23:30:00.000Z"))
    }

    @MainActor
    func testTheChosenTimeMovesOnceTheTasksLatestWorklogRulesItOut() async throws {
        let fixture = try await opened(active: running)
        defer { fixture.cleanup() }
        let store = fixture.features.quickTrack
        // The core preselects 23:30 until it knows that the task was tracked until 23:40.
        fixture.rules.switchTimesAnswer = { request in
            request.taskEnd == nil
                ? answer(quarterHours, preselected: 2) : answer(Array(quarterHours.suffix(2)), preselected: 1)
        }
        var rejected = 0
        store.onReject = { rejected += 1 }
        store.beginSince()
        XCTAssertEqual(store.content.since?.chosen, date("2024-12-31T23:30:00.000Z"))
        try await answerHistory(fixture, latestEnd: "2024-12-31T23:40:00.000Z")
        XCTAssertEqual(rejected, 0, "Nobody pressed Return.")
        XCTAssertEqual(fixture.rules.switchTimesRequests.last?.taskEnd, "2024-12-31T23:40:00.000Z")
        XCTAssertEqual(store.content.since?.options.map(\.time), ["23:45", "00:00"])
        XCTAssertEqual(store.content.since?.chosen, date("2025-01-01T00:00:00.000Z"))
    }

    @MainActor
    func testTheTasksLatestWorklogKeepsAChosenTimeThatStillWorks() async throws {
        let fixture = try await opened(active: running)
        defer { fixture.cleanup() }
        let store = fixture.features.quickTrack
        store.beginSince()
        store.moveSince(earlier: true)
        try await answerHistory(fixture, latestEnd: "2024-12-31T22:30:00.000Z")
        XCTAssertEqual(fixture.rules.switchTimesRequests.last?.taskEnd, "2024-12-31T22:30:00.000Z")
        XCTAssertEqual(store.content.since?.chosen, date("2024-12-31T23:45:00.000Z"))
    }

    @MainActor
    func testReturnWaitsForTheTasksLatestWorklog() async throws {
        let fixture = try await opened(active: running)
        defer { fixture.cleanup() }
        let store = fixture.features.quickTrack
        store.beginSince()
        XCTAssertEqual(store.content.since?.chosen, date("2025-01-01T00:00:00.000Z"))
        store.activate()
        XCTAssertTrue(store.isPresented)
        XCTAssertFalse(fixture.client.operations.contains { if case .start = $0 { true } else { false } })
        try await answerHistory(fixture, latestEnd: "2024-12-31T22:30:00.000Z")
        let start = try await fixture.client.next()
        XCTAssertEqual(
            start.operation, .start(task: secondTask.id, expected: running.id, at: "2025-01-01T00:00:00.000Z"))
    }

    @MainActor
    func testAWaitingReturnIsRejectedWhenItsTimeOverlaps() async throws {
        let fixture = try await opened(active: running)
        defer { fixture.cleanup() }
        let store = fixture.features.quickTrack
        fixture.rules.switchTimesAnswer = { request in
            request.taskEnd == nil
                ? answer(quarterHours, preselected: 2) : answer(Array(quarterHours.suffix(2)), preselected: 1)
        }
        var rejected = 0
        store.onReject = { rejected += 1 }
        store.beginSince()
        XCTAssertEqual(store.content.since?.chosen, date("2024-12-31T23:30:00.000Z"))
        store.activate()
        try await answerHistory(fixture, latestEnd: "2024-12-31T23:40:00.000Z")
        XCTAssertEqual(rejected, 1)
        XCTAssertTrue(store.isPresented, "Return didn't mean the newly highlighted time.")
        XCTAssertFalse(fixture.client.hasPendingRequests)
    }

    @MainActor
    func testClosingTheDialogDropsAWaitingReturn() async throws {
        let fixture = try await opened(active: running)
        defer { fixture.cleanup() }
        let store = fixture.features.quickTrack
        fixture.rules.switchTimesAnswer = { request in
            request.taskEnd == nil ? answer(quarterHours, preselected: 2) : answer([], message: "Tracked until 00:00.")
        }
        var rejected = 0
        store.onReject = { rejected += 1 }
        store.beginSince()
        XCTAssertNotNil(store.content.since?.chosen)
        store.activate()
        store.close()
        try await answerHistory(fixture, latestEnd: "2025-01-01T00:00:00.000Z")
        XCTAssertEqual(rejected, 0, "The closed dialog doesn't beep.")
        XCTAssertFalse(fixture.client.hasPendingRequests, "No switch is sent.")
    }

    @MainActor
    func testChangingTheTimeDropsAWaitingReturn() async throws {
        let fixture = try await opened(active: running)
        defer { fixture.cleanup() }
        let store = fixture.features.quickTrack
        for change in [{ store.setFieldText("-20") }, { _ = store.moveSince(earlier: true) }] {
            store.beginSince()
            store.activate()
            change()
            try await answerHistory(fixture, latestEnd: nil)
            XCTAssertTrue(store.isPresented)
            store.cancel()
        }
    }

    @MainActor
    func testAWaitingReturnSwitchesAtATypedTimeWhenTheReadFails() async throws {
        let fixture = try await opened(active: running)
        defer { fixture.cleanup() }
        let store = fixture.features.quickTrack
        store.beginSince()
        store.setFieldText("-20")
        store.activate()
        let history = try await fixture.client.next()
        history.fail(BridgeFailure(message: "offline"))
        let start = try await fixture.client.next()
        XCTAssertEqual(
            start.operation, .start(task: secondTask.id, expected: running.id, at: "2024-12-31T23:40:00.000Z"))
    }

    @MainActor
    func testArrowsMoveTheSuggestionAndStopAtTheEnds() async throws {
        let fixture = try await opened(active: running)
        defer { fixture.cleanup() }
        let store = fixture.features.quickTrack
        store.beginSince()
        XCTAssertTrue(store.moveSince(earlier: false))
        XCTAssertEqual(store.content.since?.selected, 4)
        XCTAssertTrue(store.moveSince(earlier: true))
        XCTAssertTrue(store.moveSince(earlier: true))
        XCTAssertEqual(store.content.since?.chosen, date("2024-12-31T23:30:00.000Z"))
        for _ in 0..<5 { store.moveSince(earlier: true) }
        XCTAssertEqual(store.content.since?.selected, 0)
        XCTAssertTrue(store.moveSince(earlier: false))
        XCTAssertEqual(store.content.since?.selected, 1)
        store.moveHighlight(down: false)
        XCTAssertEqual(store.content.highlight, .task(secondTask.id), "Up and down don't act in the step.")
    }

    @MainActor
    func testATypedTimeReplacesTheSuggestionsAndShowsTheCoresProblem() async throws {
        let fixture = try await opened(active: running)
        defer { fixture.cleanup() }
        let store = fixture.features.quickTrack
        store.beginSince()
        store.setFieldText("-20")
        XCTAssertEqual(store.fieldText, "-20")
        XCTAssertEqual(store.query, "", "The typed time doesn't change the search.")
        XCTAssertFalse(store.moveSince(earlier: true), "The arrows move the text cursor while a time is typed.")
        XCTAssertNil(store.content.since?.selected)
        XCTAssertEqual(fixture.rules.switchTimesRequests.last?.typed, "-20")
        XCTAssertEqual(store.content.since?.started?.span, "23:40–now")
        store.setFieldText("-90")
        XCTAssertNil(store.content.since?.chosen)
        XCTAssertEqual(store.content.since?.problem, "First task started at 22:50. Pick a later time.")
        XCTAssertNil(store.content.since?.chosenText)
        XCTAssertNil(store.content.since?.stopped)
        XCTAssertEqual(store.content.since?.options.count, 5, "The suggestions stay while a time is typed.")
        var rejected = 0
        store.onReject = { rejected += 1 }
        store.activate()
        XCTAssertEqual(rejected, 1)
        XCTAssertTrue(store.isPresented)
        store.setFieldText("  ")
        XCTAssertEqual(store.content.since?.selected, 4)
        XCTAssertNil(fixture.rules.switchTimesRequests.last?.typed, "Blank text asks for the suggestions.")
    }

    @MainActor
    func testReturnSwitchesAtTheChosenTimeAndCloses() async throws {
        let fixture = try await opened(active: running)
        defer { fixture.cleanup() }
        let store = fixture.features.quickTrack
        try await pickTime(fixture)
        store.moveSince(earlier: true)
        store.activate()
        let start = try await fixture.client.next()
        XCTAssertEqual(
            start.operation, .start(task: secondTask.id, expected: running.id, at: "2024-12-31T23:45:00.000Z"))
        XCTAssertNotNil(store.content.since, "The step stays while the request runs.")
        try await fixture.update("the accepted switch") {
            start.succeed(TaskListResources(tasks: [firstTask, secondTask], active: running))
        } until: {
            !store.isPresented
        }
    }

    @MainActor
    func testReturnSwitchesAtATypedTime() async throws {
        let fixture = try await opened(active: running)
        defer { fixture.cleanup() }
        let store = fixture.features.quickTrack
        try await pickTime(fixture)
        store.setFieldText("-20")
        store.activate()
        let start = try await fixture.client.next()
        XCTAssertEqual(
            start.operation, .start(task: secondTask.id, expected: running.id, at: "2024-12-31T23:40:00.000Z"))
    }

    @MainActor
    func testClickingASuggestionThatMovedOutIsRejected() async throws {
        let fixture = try await opened(active: running)
        defer { fixture.cleanup() }
        let store = fixture.features.quickTrack
        try await pickTime(fixture)
        var rejected = 0
        store.onReject = { rejected += 1 }
        store.chooseSince(date("2024-12-31T22:45:00.000Z"))
        XCTAssertEqual(rejected, 1)
        XCTAssertTrue(store.isPresented)
        XCTAssertFalse(fixture.client.hasPendingRequests, "No switch is sent.")
    }

    @MainActor
    func testClickingASuggestionSwitchesAtIt() async throws {
        let fixture = try await opened(active: running)
        defer { fixture.cleanup() }
        let store = fixture.features.quickTrack
        try await pickTime(fixture)
        store.setFieldText("-5")
        store.chooseSince(date("2024-12-31T23:30:00.000Z"))
        let start = try await fixture.client.next()
        XCTAssertEqual(
            start.operation, .start(task: secondTask.id, expected: running.id, at: "2024-12-31T23:30:00.000Z"))
    }

    @MainActor
    func testWithoutSuggestionsTheCoresMessageShowsAndReturnIsRejected() async throws {
        let fixture = try await opened(active: running)
        defer { fixture.cleanup() }
        fixture.rules.switchTimesAnswer = { _ in
            answer([], message: "First task started less than 5 minutes ago.")
        }
        let store = fixture.features.quickTrack
        store.beginSince()
        XCTAssertEqual(store.content.since?.options, [])
        XCTAssertNil(store.content.since?.selected)
        XCTAssertEqual(store.content.since?.problem, "First task started less than 5 minutes ago.")
        XCTAssertTrue(store.moveSince(earlier: true), "The arrows still belong to the step.")
        var rejected = 0
        store.onReject = { rejected += 1 }
        store.activate()
        XCTAssertEqual(rejected, 1)
    }

    @MainActor
    func testAFailedAnswerShowsItsError() async throws {
        let fixture = try await opened(active: running)
        defer { fixture.cleanup() }
        fixture.rules.switchTimesAnswer = { _ in #"{"error":"Invalid time zone"}"# }
        let store = fixture.features.quickTrack
        store.beginSince()
        XCTAssertEqual(store.content.since?.options, [])
        XCTAssertNil(store.content.since?.chosen)
        XCTAssertEqual(store.content.since?.problem, "Invalid time zone")
    }

    @MainActor
    func testEscapeGoesBackToTheListAndKeepsTheSearch() async throws {
        let fixture = try await opened(active: running)
        defer { fixture.cleanup() }
        let store = fixture.features.quickTrack
        store.beginSince()
        store.setFieldText("-5")
        store.cancel()
        XCTAssertNil(store.content.since)
        XCTAssertTrue(store.isPresented)
        XCTAssertEqual(store.content.highlight, .task(secondTask.id))
        XCTAssertEqual(store.fieldText, "")
        XCTAssertTrue(store.beginSince())
        XCTAssertEqual(store.fieldText, "", "Opening the step again starts without the earlier typed time.")
    }

    @MainActor
    func testTabNeedsAHighlightedTask() async throws {
        let fixture = try await opened(active: running)
        defer { fixture.cleanup() }
        let store = fixture.features.quickTrack
        store.moveHighlight(down: false)
        XCTAssertEqual(store.content.highlight, .header)
        XCTAssertFalse(store.beginSince())
        XCTAssertNil(store.content.since)
    }

    @MainActor
    func testWhileIdleThereIsNoStep() async throws {
        let fixture = try await opened(active: nil)
        defer { fixture.cleanup() }
        let store = fixture.features.quickTrack
        XCTAssertFalse(store.content.canPickStart)
        XCTAssertFalse(store.beginSince())
        XCTAssertNil(store.content.since)
    }

    @MainActor
    func testTheStepClosesWhenTrackingStops() async throws {
        let fixture = try await opened(active: running)
        defer { fixture.cleanup() }
        let store = fixture.features.quickTrack
        store.beginSince()
        store.setFieldText("-5")
        fixture.features.tracking.acceptTaskList(active: nil)
        XCTAssertNil(store.content.since)
        XCTAssertEqual(store.fieldText, "", "The field shows the search again.")
        var rejected = 0
        store.onReject = { rejected += 1 }
        store.activate()
        XCTAssertEqual(rejected, 1, "Return doesn't switch without a running worklog.")
        XCTAssertTrue(store.isPresented)
        fixture.features.tracking.acceptTaskList(active: running)
        XCTAssertNil(store.content.since, "The dropped step doesn't come back.")
    }

    @MainActor
    func testAWaitingReturnEndsAStepThatNoLongerShows() async throws {
        let fixture = try await opened(active: running)
        defer { fixture.cleanup() }
        let store = fixture.features.quickTrack
        var rejected = 0
        store.onReject = { rejected += 1 }
        store.beginSince()
        XCTAssertNotNil(store.content.since?.chosen)
        store.activate()
        fixture.features.tracking.acceptTaskList(active: nil)
        try await answerHistory(fixture, latestEnd: "2024-12-31T22:30:00.000Z")
        XCTAssertEqual(rejected, 1, "Return meant the backdated switch.")
        store.activate()
        XCTAssertEqual(rejected, 1, "The next Return starts the highlighted task.")
        let start = try await fixture.client.next()
        XCTAssertEqual(start.operation, .start(task: secondTask.id, expected: nil, at: "2025-01-01T00:00:00.000Z"))
    }

    @MainActor
    func testTheStepHidesWhenItsTaskLeavesTheList() async throws {
        let fixture = try await opened(active: running)
        defer { fixture.cleanup() }
        let store = fixture.features.quickTrack
        store.beginSince()
        store.setFieldText("-5")
        XCTAssertEqual(store.content.since?.task, secondTask)
        // Another machine archived the step's task; the running task stays listed.
        _ = fixture.features.taskCatalog.acceptTaskList([firstTask], previousActive: running, active: running)
        XCTAssertNil(store.content.since)
        XCTAssertEqual(store.fieldText, "", "The field shows the search again.")
    }

    @MainActor
    func testTheStepHidesWhenAnotherWorklogStartsElsewhere() async throws {
        let fixture = try await opened(active: running)
        defer { fixture.cleanup() }
        let store = fixture.features.quickTrack
        store.beginSince()
        // Another machine switched to the step's own task.
        fixture.features.tracking.acceptTaskList(
            active: WorklogItem(id: "worklog-later", taskId: secondTask.id, start: "2025-01-01T00:00:00.000Z", end: nil)
        )
        XCTAssertNil(store.content.since)
        XCTAssertEqual(store.fieldText, "")
    }

    @MainActor
    func testTabWaitsForTheSearchOfATypedQuery() async throws {
        let fixture = try await opened(active: running)
        defer { fixture.cleanup() }
        let store = fixture.features.quickTrack
        var rejected = 0
        store.onReject = { rejected += 1 }
        store.setQuery("sec")
        // A row of the previous query is highlighted while the new search runs.
        store.highlight(.task(firstTask.id))
        XCTAssertTrue(store.beginSince(), "Tab waits instead of beeping.")
        XCTAssertNil(store.content.since, "The rows still belong to the previous query.")
        let search = try await fixture.client.next()
        try await fixture.update("the search result") {
            search.found([secondTask.id])
        } until: {
            !store.isSearching
        }
        XCTAssertEqual(store.content.since?.task, secondTask)
        XCTAssertEqual(rejected, 0)
    }

    @MainActor
    func testAClickedRowOpensTheStepWhileASearchRuns() async throws {
        let fixture = try await opened(active: running)
        defer { fixture.cleanup() }
        let store = fixture.features.quickTrack
        store.setQuery("sec")
        XCTAssertTrue(store.beginSince(taskID: secondTask.id), "A clicked row is on screen.")
        XCTAssertEqual(store.content.since?.task, secondTask)
    }

    @MainActor
    func testAClickOnARowThatCantStartDropsAWaitingTab() async throws {
        let fixture = try await opened(active: running)
        defer { fixture.cleanup() }
        let store = fixture.features.quickTrack
        store.setQuery("sec")
        store.beginSince()
        XCTAssertFalse(store.beginSince(taskID: firstTask.id))
        let search = try await fixture.client.next()
        try await fixture.update("the search result") {
            search.found([secondTask.id])
        } until: {
            !store.isSearching
        }
        XCTAssertNil(store.content.since)
    }

    @MainActor
    func testTabAfterASearchRejectsAResultThatCantStart() async throws {
        let fixture = try await opened(active: running)
        defer { fixture.cleanup() }
        let store = fixture.features.quickTrack
        var rejected = 0
        store.onReject = { rejected += 1 }
        store.setQuery("fir")
        store.beginSince()
        let search = try await fixture.client.next()
        try await fixture.update("the search result") {
            search.found([firstTask.id])
        } until: {
            !store.isSearching
        }
        XCTAssertNil(store.content.since)
        XCTAssertEqual(rejected, 1)
    }

    @MainActor
    func testTabDoesNothingAfterAFailedSearch() async throws {
        let fixture = try await opened(active: running)
        defer { fixture.cleanup() }
        let store = fixture.features.quickTrack
        var rejected = 0
        store.onReject = { rejected += 1 }
        store.setQuery("sec")
        store.beginSince()
        let search = try await fixture.client.next()
        try await fixture.update("the failed search") {
            search.fail(BridgeFailure(message: "offline"))
        } until: {
            !store.isSearching
        }
        XCTAssertNil(store.content.since)
        XCTAssertEqual(rejected, 0)
    }

    @MainActor
    func testTypingAfterTrackingStoppedSearchesAgain() async throws {
        let fixture = try await opened(active: running)
        defer { fixture.cleanup() }
        let store = fixture.features.quickTrack
        store.beginSince()
        fixture.features.tracking.acceptTaskList(active: nil)
        store.setFieldText("sec")
        XCTAssertEqual(store.query, "sec")
        XCTAssertEqual(store.fieldText, "sec")
        fixture.features.tracking.acceptTaskList(active: running)
        XCTAssertNil(store.content.since)
    }

    @MainActor
    func testTheRowButtonOpensTheStepForItsTask() async throws {
        let fixture = try await opened(active: running)
        defer { fixture.cleanup() }
        let store = fixture.features.quickTrack
        store.moveHighlight(down: false)
        XCTAssertTrue(store.beginSince(taskID: secondTask.id))
        XCTAssertEqual(store.content.highlight, .task(secondTask.id))
        XCTAssertEqual(store.content.since?.task, secondTask)
    }

    @MainActor
    func testTheStepNeedsAStartableListedTask() async throws {
        let fixture = try await opened(active: running)
        defer { fixture.cleanup() }
        let store = fixture.features.quickTrack
        XCTAssertFalse(store.beginSince(taskID: "missing"))
        XCTAssertFalse(store.beginSince(taskID: firstTask.id), "The running task isn't in the list.")
        XCTAssertNil(store.content.since)
    }

    @MainActor
    func testTheSavedIntervalIsAskedForAndAChangeIsSaved() async throws {
        let repository = MemorySwitchTimeInterval(.thirty)
        let fixture = try await opened(active: running, interval: repository)
        defer { fixture.cleanup() }
        let store = fixture.features.quickTrack
        XCTAssertEqual(store.switchTimeInterval, .thirty)
        store.beginSince()
        _ = store.content
        XCTAssertEqual(fixture.rules.switchTimesRequests.last?.intervalMinutes, 30)
        store.setSwitchTimeInterval(.ten)
        XCTAssertEqual(repository.saved, [.ten])
        _ = store.content
        XCTAssertEqual(fixture.rules.switchTimesRequests.last?.intervalMinutes, 10)
        store.setSwitchTimeInterval(.ten)
        XCTAssertEqual(repository.saved, [.ten], "An unchanged interval isn't saved again.")
    }

    @MainActor
    func testWithoutARepositoryTheIntervalIsFifteenMinutes() {
        let fixture = Fixture(calendar: utc)
        defer { fixture.cleanup() }
        XCTAssertEqual(fixture.features.quickTrack.switchTimeInterval, .fifteen)
    }

    @MainActor
    func testIntervalTitles() {
        XCTAssertEqual(
            SwitchTimeInterval.allCases.map(\.title),
            ["Every 5 minutes", "Every 10 minutes", "Every 15 minutes", "Every 30 minutes"])
    }

    @MainActor
    func testReopeningTheDialogShowsTheList() async throws {
        let fixture = try await opened(active: running)
        defer { fixture.cleanup() }
        let store = fixture.features.quickTrack
        store.beginSince()
        store.close()
        store.open()
        XCTAssertNil(store.content.since)
    }

    @MainActor
    func testClockAndMinutesText() {
        var berlin = Calendar(identifier: .gregorian)
        berlin.timeZone = TimeZone(identifier: "Europe/Berlin")!
        XCTAssertEqual(clockText(date("2024-12-31T08:05:00.000Z"), calendar: berlin), "09:05")
        XCTAssertEqual(minutesText(59), "0m")
        XCTAssertEqual(minutesText(12 * 60 + 59), "12m")
        XCTAssertEqual(minutesText(3600), "1h 00m")
        XCTAssertEqual(minutesText(3600 * 2 + 5 * 60), "2h 05m")
        XCTAssertEqual(minutesText(-5), "0m")
    }
}

private final class MemorySwitchTimeInterval: SwitchTimeIntervalRepository {
    private let initial: SwitchTimeInterval
    private(set) var saved: [SwitchTimeInterval] = []

    init(_ initial: SwitchTimeInterval) { self.initial = initial }

    func load() -> SwitchTimeInterval { initial }
    func save(_ interval: SwitchTimeInterval) { saved.append(interval) }
}
