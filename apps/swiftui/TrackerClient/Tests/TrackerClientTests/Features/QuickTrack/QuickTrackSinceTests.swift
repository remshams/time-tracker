import XCTest
@testable import TrackerClient

private let utc: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC")!
    return calendar
}()

/// 2025-01-01 at `hour`:`minute` UTC.
private func time(_ hour: Int, _ minute: Int, _ second: Int = 0) -> Date {
    utc.date(from: DateComponents(year: 2025, month: 1, day: 1, hour: hour, minute: minute, second: second))!
}

@MainActor
final class SwitchTimeRuleTests: XCTestCase {
    private func rule(now: Date, runningStart: Date) -> SwitchTimeRule {
        SwitchTimeRule(calendar: utc, now: now, runningStart: runningStart)
    }

    func testSuggestsQuarterHoursAfterTheRunningStartOldestFirst() {
        let rule = rule(now: time(10, 12, 40), runningStart: time(9, 20))
        XCTAssertEqual(rule.suggestions(), [time(9, 30), time(9, 45), time(10, 0)])
    }

    func testSuggestionsStopAtTheLimit() {
        let rule = rule(now: time(12, 0), runningStart: time(8, 0))
        XCTAssertEqual(rule.suggestions(), [time(11, 0), time(11, 15), time(11, 30), time(11, 45), time(12, 0)])
    }

    func testSuggestsMarksEveryChosenStep() {
        var rule = rule(now: time(10, 12, 40), runningStart: time(9, 20))
        rule.step = .five
        XCTAssertEqual(rule.suggestions(), [time(9, 50), time(9, 55), time(10, 0), time(10, 5), time(10, 10)])
        rule.step = .ten
        XCTAssertEqual(rule.suggestions(), [time(9, 30), time(9, 40), time(9, 50), time(10, 0), time(10, 10)])
        rule.step = .thirty
        XCTAssertEqual(rule.suggestions(), [time(9, 30), time(10, 0)])
        XCTAssertEqual(rule.preferredIndex(in: rule.suggestions()), 1)
    }

    func testFallsBackToFiveMinuteMarksWhenNoStepFits() {
        var rule = rule(now: time(10, 24), runningStart: time(10, 2))
        rule.step = .thirty
        XCTAssertEqual(rule.suggestions(), [time(10, 5), time(10, 10), time(10, 15), time(10, 20)])
    }

    func testStepTitles() {
        XCTAssertEqual(
            SwitchTimeStep.allCases.map(\.title),
            [
                "Every 5 minutes", "Every 10 minutes", "Every 15 minutes", "Every 30 minutes",
            ])
    }

    func testFallsBackToFiveMinuteMarksWhenNoQuarterHourFits() {
        let rule = rule(now: time(10, 14), runningStart: time(10, 2))
        XCTAssertEqual(rule.suggestions(), [time(10, 5), time(10, 10)])
    }

    func testPrefersTheNewestFullOrHalfHour() {
        let rule = rule(now: time(10, 50), runningStart: time(9, 0))
        XCTAssertEqual(rule.preferredIndex(in: [time(10, 15), time(10, 30), time(10, 45)]), 1)
        XCTAssertEqual(rule.preferredIndex(in: [time(10, 15), time(10, 45)]), 1)
        XCTAssertEqual(rule.preferredIndex(in: [time(10, 0), time(10, 30), time(10, 45)]), 1)
        XCTAssertNil(rule.preferredIndex(in: []))
    }

    func testReadsTypedClockTimes() {
        let rule = rule(now: time(16, 0), runningStart: time(8, 0))
        for (text, expected) in [
            ("9:45", time(9, 45)), ("09:45", time(9, 45)), ("9.45", time(9, 45)), ("945", time(9, 45)),
            ("1530", time(15, 30)), ("9", time(9, 0)), (" 14 ", time(14, 0)),
        ] {
            XCTAssertEqual(try? rule.parse(text).get(), expected, text)
        }
    }

    func testReadsMinutesAgo() {
        let rule = rule(now: time(16, 0), runningStart: time(8, 0))
        XCTAssertEqual(try? rule.parse("-15").get(), time(15, 45))
        XCTAssertEqual(try? rule.parse("40m").get(), time(15, 20))
    }

    func testRejectsUnreadableTimes() {
        let rule = rule(now: time(16, 0), runningStart: time(8, 0))
        for text in ["", "abc", "9:5", "25", "9:60", "12345", "-0", "-x", "m", "1:2:3"] {
            XCTAssertEqual(rule.parse(text), .failure(.unreadable), text)
        }
    }

    func testRejectsTimesAheadOfNowOrNotAfterTheRunningStart() {
        let rule = rule(now: time(16, 0), runningStart: time(8, 0))
        XCTAssertEqual(rule.parse("16:01"), .failure(.inFuture))
        XCTAssertEqual(try? rule.parse("16:00").get(), time(16, 0))
        XCTAssertEqual(rule.parse("8"), .failure(.notAfterStart(time(8, 0))))
        XCTAssertEqual(rule.parse("7:30"), .failure(.notAfterStart(time(8, 0))))
        XCTAssertEqual(try? rule.parse("8:01").get(), time(8, 1))
    }

    func testClockTextUsesTheCalendarsTimeZone() {
        XCTAssertEqual(clockText(time(9, 5), calendar: utc), "09:05")
    }

    func testMinutesTextShowsWholeMinutesAndHours() {
        XCTAssertEqual(minutesText(59), "0m")
        XCTAssertEqual(minutesText(12 * 60 + 59), "12m")
        XCTAssertEqual(minutesText(3600), "1h 00m")
        XCTAssertEqual(minutesText(3600 * 2 + 5 * 60), "2h 05m")
        XCTAssertEqual(minutesText(-5), "0m")
    }
}

final class QuickTrackSinceTests: XCTestCase {
    /// A worklog of the first task that started at 22:50 UTC, 70 minutes before the fake clock's midnight.
    private let running = WorklogItem(
        id: "worklog-running", taskId: firstTask.id, start: "2024-12-31T22:50:00.000Z", end: nil)

    @MainActor
    private func opened(active: WorklogItem?) async throws -> Fixture {
        let fixture = Fixture(calendar: utc)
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

    @MainActor
    func testTabOpensTheStepWithTheNewestFullHourPreselectedAndAPreview() async throws {
        let fixture = try await opened(active: running)
        defer { fixture.cleanup() }
        let store = fixture.features.quickTrack
        XCTAssertTrue(store.beginSince())
        XCTAssertFalse(store.beginSince(), "The step already shows.")
        let since = try XCTUnwrap(store.content.since)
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
        XCTAssertEqual(store.fieldText, "")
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
        XCTAssertEqual(store.content.since?.chosen, time(23, 30).addingTimeInterval(-86400))
        for _ in 0..<5 { store.moveSince(earlier: true) }
        XCTAssertEqual(store.content.since?.selected, 0)
        store.moveHighlight(down: false)
        XCTAssertEqual(store.content.highlight, .task(secondTask.id), "Up and down don't act in the step.")
    }

    @MainActor
    func testATypedTimeReplacesTheSuggestionsAndExplainsAProblem() async throws {
        let fixture = try await opened(active: running)
        defer { fixture.cleanup() }
        let store = fixture.features.quickTrack
        store.beginSince()
        store.setFieldText("-20")
        XCTAssertEqual(store.fieldText, "-20")
        XCTAssertEqual(store.query, "", "The typed time doesn't change the search.")
        XCTAssertFalse(store.moveSince(earlier: true), "The arrows move the text cursor while a time is typed.")
        XCTAssertNil(store.content.since?.selected)
        XCTAssertEqual(store.content.since?.started?.span, "23:40–now")
        store.setFieldText("-90")
        XCTAssertNil(store.content.since?.chosen)
        XCTAssertEqual(store.content.since?.problem, "First task started at 22:50. Pick a later time.")
        XCTAssertNil(store.content.since?.chosenText)
        XCTAssertNil(store.content.since?.stopped)
        XCTAssertEqual(store.content.since?.options.count, 5, "The suggestions stay while a time is typed.")
        store.setFieldText("abc")
        XCTAssertEqual(store.content.since?.problem, "Type a time like 9:45, or -15 for 15 minutes ago.")
        var rejected = 0
        store.onReject = { rejected += 1 }
        store.activate()
        XCTAssertEqual(rejected, 1)
        XCTAssertTrue(store.isPresented)
    }

    @MainActor
    func testReturnSwitchesAtTheChosenTimeAndCloses() async throws {
        let fixture = try await opened(active: running)
        defer { fixture.cleanup() }
        let store = fixture.features.quickTrack
        store.beginSince()
        store.moveSince(earlier: true)
        store.activate()
        XCTAssertFalse(store.isPresented)
        let start = try await fixture.client.next()
        XCTAssertEqual(
            start.operation, .start(task: secondTask.id, expected: running.id, at: "2024-12-31T23:45:00.000Z"))
    }

    @MainActor
    func testClickingASuggestionSwitchesAtIt() async throws {
        let fixture = try await opened(active: running)
        defer { fixture.cleanup() }
        let store = fixture.features.quickTrack
        store.beginSince()
        store.setFieldText("-5")
        store.chooseSince(2)
        let start = try await fixture.client.next()
        XCTAssertEqual(
            start.operation, .start(task: secondTask.id, expected: running.id, at: "2024-12-31T23:30:00.000Z"))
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
    func testTheSavedStepSetsTheSuggestionsAndAChangeIsSaved() async throws {
        let repository = MemorySwitchTimeStep(.thirty)
        let fixture = Fixture(calendar: utc, switchTimeStep: repository)
        defer { fixture.cleanup() }
        fixture.sync.setWindowVisible(true)
        try await fixture.start(TaskListResources(tasks: [firstTask, secondTask], active: running))
        let store = fixture.features.quickTrack
        XCTAssertEqual(store.switchTimeStep, .thirty)
        store.open()
        let search = try await fixture.client.next()
        try await fixture.update("the search result") {
            search.found([secondTask.id])
        } until: {
            !store.isSearching
        }
        store.moveHighlight(down: true)
        store.beginSince()
        XCTAssertEqual(store.content.since?.options.map(\.time), ["23:00", "23:30", "00:00"])
        XCTAssertEqual(store.content.since?.selected, 2)
        store.setSwitchTimeStep(.ten)
        XCTAssertEqual(repository.saved, [.ten])
        XCTAssertEqual(store.content.since?.options.map(\.time), ["23:20", "23:30", "23:40", "23:50", "00:00"])
        store.setSwitchTimeStep(.ten)
        XCTAssertEqual(repository.saved, [.ten], "An unchanged step isn't saved again.")
    }

    @MainActor
    func testWithoutARepositoryTheStepIsFifteenMinutes() {
        let fixture = Fixture(calendar: utc)
        defer { fixture.cleanup() }
        XCTAssertEqual(fixture.features.quickTrack.switchTimeStep, .fifteen)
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
}

private final class MemorySwitchTimeStep: SwitchTimeStepRepository {
    private let initial: SwitchTimeStep
    private(set) var saved: [SwitchTimeStep] = []

    init(_ initial: SwitchTimeStep) { self.initial = initial }

    func load() -> SwitchTimeStep { initial }
    func save(_ step: SwitchTimeStep) { saved.append(step) }
}
