import AppKit
import XCTest

@MainActor
extension TrackerUITestCase {
    var quickTrackSearch: XCUIElement { element("quick-track.search") }

    func quickTrackRow(_ task: FixtureTask) -> XCUIElement { element("quick-track.task.\(task.id)") }

    /// Presses the default Quick Track shortcut, ⌃⌥Space, and waits for the search field.
    func openQuickTrack() {
        app.typeKey(" ", modifierFlags: [.control, .option])
        XCTAssertTrue(quickTrackSearch.waitForExistence(timeout: timeout), "The Quick Track dialog did not open.")
    }

    func waitForQuickTrackToClose(_ description: String = "The Quick Track dialog closes") {
        waitUntil(description) { !self.quickTrackSearch.exists }
    }

    /// Waits until the dialog's header shows `task` running, which means the app finished its tracking request.
    func waitForQuickTrackHeader(tracking task: FixtureTask) {
        let header = element("quick-track.header")
        waitUntil("The header shows \(task.name) running") { header.label == "Tracking \(task.name)" }
    }

    /// Waits until `task`'s row can start, which means no tracking request is running.
    func waitForStartableQuickTrackRow(_ task: FixtureTask) {
        let row = quickTrackRow(task)
        waitUntil("\(task.name) can start") { row.exists && !row.label.hasSuffix(", unavailable") }
    }
}

@MainActor
class QuickTrackUITests: TrackerUITestCase {
    func testTypingAndReturnStartTheFirstMatchAndClose() throws {
        _ = try fixture.create("Planning")
        let review = try fixture.create("Code review")
        launch()
        openQuickTrack()
        quickTrackSearch.typeText("revi")
        let row = quickTrackRow(review)
        waitUntil("The first match is highlighted") { row.exists && (row.value as? String) == "Highlighted" }
        app.typeKey(.return, modifierFlags: [])
        assertRunning(review)
        waitForQuickTrackToClose()
    }

    func testArrowKeysSwitchTasksAndTheHeaderStopsTracking() throws {
        let running = try fixture.create("Running task")
        let other = try fixture.create("Other task")
        _ = try fixture.start(running)
        launch()
        openQuickTrack()
        XCTAssertFalse(quickTrackRow(running).exists, "The running task shows only in the header.")
        XCTAssertTrue(quickTrackRow(other).waitForExistence(timeout: timeout))
        app.typeKey(.return, modifierFlags: [])
        // Give a wrongly handled Return time to act before checking that nothing changed.
        Thread.sleep(forTimeInterval: 1)
        XCTAssertTrue(quickTrackSearch.exists, "Return does nothing while no row is highlighted.")
        XCTAssertEqual(try fixture.activeWorklog()?.taskID, running.id)
        app.typeKey(.downArrow, modifierFlags: [])
        app.typeKey(.return, modifierFlags: [])
        assertRunning(other)
        waitForQuickTrackToClose()

        openQuickTrack()
        waitForQuickTrackHeader(tracking: other)
        app.typeKey(.upArrow, modifierFlags: [])
        app.typeKey(.return, modifierFlags: [])
        assertStopped()
        waitForQuickTrackToClose()
    }

    func testStopButtonAndRowClickWork() throws {
        let running = try fixture.create("Running task")
        let other = try fixture.create("Other task")
        _ = try fixture.start(running)
        launch()
        openQuickTrack()
        let stop = element("quick-track.stop")
        XCTAssertTrue(stop.waitForExistence(timeout: timeout))
        stop.click()
        assertStopped()
        waitForQuickTrackToClose()

        openQuickTrack()
        let row = quickTrackRow(other)
        waitForStartableQuickTrackRow(other)
        row.click()
        assertRunning(other)
        waitForQuickTrackToClose()
    }

    /// A fixture timestamp. A whole second, such as a switch on a half hour, has no fractional part.
    private func fixtureDate(_ text: String) -> Date? {
        let parser = ISO8601DateFormatter()
        parser.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = parser.date(from: text) { return date }
        parser.formatOptions = [.withInternetDateTime]
        return parser.date(from: text)
    }

    /// The running task started two hours ago, so the since step offers quarter hours and preselects the newest full
    /// or half hour.
    private func startedTwoHoursAgo() throws -> (running: FixtureTask, meeting: FixtureTask, started: Date) {
        let started = Date().addingTimeInterval(-7_200)
        let running = try fixture.create("Feature work", at: started)
        let meeting = try fixture.create("Meeting", at: started)
        _ = try fixture.start(running, at: started)
        return (running, meeting, started)
    }

    /// Checks that `meeting` runs since a full or half hour of the last half hour, and that the running task's
    /// worklog ends there.
    private func assertSwitchedAtTheLastHalfHour(from running: FixtureTask, to meeting: FixtureTask) throws {
        assertRunning(meeting)
        let active = try XCTUnwrap(try fixture.activeWorklog())
        let start = try XCTUnwrap(fixtureDate(active.start))
        XCTAssertEqual(Calendar.current.component(.minute, from: start) % 30, 0, "Switched at \(active.start)")
        XCTAssertEqual(Calendar.current.component(.second, from: start), 0)
        XCTAssertLessThanOrEqual(Date().timeIntervalSince(start), 31 * 60)
        let stopped = try XCTUnwrap(try fixture.worklogs(running).first { $0.end != nil })
        XCTAssertEqual(stopped.end, active.start, "The running worklog ends where the meeting starts.")
    }

    func testTabPicksAnEarlierStartAndReturnSwitchesThere() throws {
        let (running, meeting, _) = try startedTwoHoursAgo()
        launch()
        openQuickTrack()
        quickTrackSearch.typeText("meet")
        let row = quickTrackRow(meeting)
        waitUntil("The meeting is highlighted") { row.exists && (row.value as? String) == "Highlighted" }
        XCTAssertTrue(element("quick-track.started-earlier").exists, "The highlighted row offers the step.")
        app.typeKey(.tab, modifierFlags: [])
        XCTAssertTrue(element("quick-track.since").waitForExistence(timeout: timeout), "Tab opens the since step.")
        XCTAssertTrue(element("quick-track.since.preview").exists)
        app.typeKey(.return, modifierFlags: [])
        waitForQuickTrackToClose()
        try assertSwitchedAtTheLastHalfHour(from: running, to: meeting)
    }

    func testStartedEarlierButtonAndEscapeGoBackAndForth() throws {
        let (running, meeting, _) = try startedTwoHoursAgo()
        launch()
        openQuickTrack()
        quickTrackSearch.typeText("meet")
        let button = element("quick-track.started-earlier")
        XCTAssertTrue(button.waitForExistence(timeout: timeout))
        button.click()
        let since = element("quick-track.since")
        XCTAssertTrue(since.waitForExistence(timeout: timeout), "The button opens the since step.")
        app.typeKey(.escape, modifierFlags: [])
        waitUntil("Escape goes back to the list") { !since.exists && self.quickTrackRow(meeting).exists }
        XCTAssertEqual(quickTrackSearch.value as? String, "meet", "The search stays.")
        app.typeKey(.tab, modifierFlags: [])
        XCTAssertTrue(since.waitForExistence(timeout: timeout))
        quickTrackSearch.typeText("-1")
        XCTAssertTrue(element("quick-track.since.preview").waitForExistence(timeout: timeout))
        app.typeKey(.return, modifierFlags: [])
        waitForQuickTrackToClose()
        assertRunning(meeting)
        let active = try XCTUnwrap(try fixture.activeWorklog())
        let start = try XCTUnwrap(fixtureDate(active.start))
        XCTAssertEqual(Date().timeIntervalSince(start), 60, accuracy: 30, "A typed -1 switches a minute ago.")
        XCTAssertEqual(try fixture.worklogs(running).first { $0.end != nil }?.end, active.start)
    }

    func testTheSettingsIntervalChangesTheSuggestionsAndIsKept() throws {
        let (running, meeting, _) = try startedTwoHoursAgo()
        launch()
        openSettings()
        let picker = element("settings.switch-time-interval")
        XCTAssertTrue(picker.waitForExistence(timeout: timeout))
        XCTAssertEqual(picker.value as? String, "Every 15 minutes")
        picker.click()
        let item = app.menuItems["Every 10 minutes"].firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: timeout))
        item.click()
        waitUntil("Settings selects 10 minutes") { picker.value as? String == "Every 10 minutes" }
        relaunch()
        openSettings()
        XCTAssertEqual(element("settings.switch-time-interval").value as? String, "Every 10 minutes")
        openQuickTrack()
        quickTrackSearch.typeText("meet")
        let row = quickTrackRow(meeting)
        waitUntil("The meeting is highlighted") { row.exists && (row.value as? String) == "Highlighted" }
        app.typeKey(.tab, modifierFlags: [])
        XCTAssertTrue(element("quick-track.since").waitForExistence(timeout: timeout))
        // The newest full or half hour is preselected; one step earlier is ten minutes before it.
        app.typeKey(.leftArrow, modifierFlags: [])
        app.typeKey(.return, modifierFlags: [])
        waitForQuickTrackToClose()
        assertRunning(meeting)
        let active = try XCTUnwrap(try fixture.activeWorklog())
        let start = try XCTUnwrap(fixtureDate(active.start))
        XCTAssertEqual(Calendar.current.component(.minute, from: start) % 30, 20, "Switched at \(active.start)")
        XCTAssertEqual(try fixture.worklogs(running).first { $0.end != nil }?.end, active.start)
    }

    func testEscapeClearsTheSearchThenCloses() throws {
        let task = try fixture.create("Planning")
        launch()
        openQuickTrack()
        quickTrackSearch.typeText("zzz")
        XCTAssertTrue(element("quick-track.create").waitForExistence(timeout: timeout))
        app.typeKey(.escape, modifierFlags: [])
        waitUntil("Escape clears the search") { (self.quickTrackSearch.value as? String ?? "").isEmpty }
        XCTAssertTrue(quickTrackRow(task).waitForExistence(timeout: timeout))
        app.typeKey(.escape, modifierFlags: [])
        waitForQuickTrackToClose()
        XCTAssertNil(try fixture.activeWorklog())
    }

    func testShortcutTogglesAndReopeningStartsWithAnEmptySearch() throws {
        _ = try fixture.create("Planning")
        launch()
        openQuickTrack()
        quickTrackSearch.typeText("plan")
        app.typeKey(" ", modifierFlags: [.control, .option])
        waitForQuickTrackToClose("The shortcut closes the dialog")
        openQuickTrack()
        XCTAssertEqual(quickTrackSearch.value as? String ?? "", "")
    }

    func testOpensOverAnotherAppWithoutActivatingTimeTracker() throws {
        let task = try fixture.create("Planning")
        launch()
        let finder = XCUIApplication(bundleIdentifier: "com.apple.finder")
        finder.activate()
        waitUntil("Finder is in front") { finder.state == .runningForeground }
        finder.typeKey(" ", modifierFlags: [.control, .option])
        XCTAssertTrue(quickTrackSearch.waitForExistence(timeout: timeout), "The Quick Track dialog did not open.")
        XCTAssertEqual(finder.state, .runningForeground, "Opening Quick Track must not activate Time Tracker.")
        XCTAssertNotEqual(app.state, .runningForeground)
        // typeText through Finder times out; single key presses reach the key panel like the menu test's keys do.
        for key in ["p", "l", "a", "n"] { finder.typeKey(key, modifierFlags: []) }
        finder.typeKey(.return, modifierFlags: [])
        assertRunning(task)
        waitForQuickTrackToClose()
        XCTAssertEqual(finder.state, .runningForeground, "Starting a task must leave the other app in front.")
    }

    func testClickingOutsideCloses() throws {
        _ = try fixture.create("Planning")
        launch()
        openQuickTrack()
        trackerWindow.coordinate(withNormalizedOffset: CGVector(dx: 0.05, dy: 0.95)).click()
        waitForQuickTrackToClose("Clicking outside closes the dialog")
        XCTAssertNil(try fixture.activeWorklog())
    }

    func testClickingInTheShadowBesideTheDialogCloses() throws {
        _ = try fixture.create("Planning")
        launch()
        openQuickTrack()
        // The header sits 20 points inside the dialog's left edge, so this click lands 10 points outside the dialog.
        element("quick-track.header").coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: -30, dy: 0)).click()
        waitForQuickTrackToClose("Clicking right beside the dialog closes it")
        XCTAssertNil(try fixture.activeWorklog())
    }

    func testCopyKeysAndContextMenuCopyTheTasksValues() throws {
        // The copied values are pinned, so today must already hold the whole 1h 23m 45s. `completedToday` would
        // shorten the worklog in the first hours after midnight.
        let duration: TimeInterval = 5_025
        let now = Date()
        let end = now.addingTimeInterval(-60)
        try XCTSkipIf(
            end.addingTimeInterval(-duration) < Calendar.current.startOfDay(for: now),
            "Less than 1h 25m of today has passed, so today can't hold the pinned duration yet.")
        let task = try fixture.create("Planning")
        _ = try fixture.completed(task, start: end.addingTimeInterval(-duration), end: end)
        launch()
        try withRestoredClipboard {
            openQuickTrack()
            app.typeKey(.downArrow, modifierFlags: [])
            app.typeKey("c", modifierFlags: .command)
            waitUntil("⌘C copies the task name") { NSPasteboard.general.string(forType: .string) == task.name }
            app.typeKey("t", modifierFlags: .command)
            waitUntil("⌘T copies the exact duration") {
                NSPasteboard.general.string(forType: .string) == "1h 23m 45s"
            }
            XCTAssertTrue(quickTrackSearch.exists, "Copying keeps the dialog open.")
            quickTrackRow(task).rightClick()
            let rounded = element("quick-track.copy.\(task.id).copyRounded")
            XCTAssertTrue(rounded.waitForExistence(timeout: timeout))
            rounded.click()
            waitUntil("The context menu copies the rounded duration") {
                NSPasteboard.general.string(forType: .string) == "1h 30m"
            }
        }
    }

    func testCommandCWithSelectedSearchTextCopiesTheText() throws {
        _ = try fixture.create("Planning")
        launch()
        try withRestoredClipboard {
            openQuickTrack()
            quickTrackSearch.typeText("plan")
            app.typeKey("a", modifierFlags: .command)
            app.typeKey("c", modifierFlags: .command)
            waitUntil("⌘C copies the selected search text") { NSPasteboard.general.string(forType: .string) == "plan" }
        }
    }

    func testCreateAndStartRowCreatesTheTaskAndStartsIt() throws {
        _ = try fixture.create("Planning")
        launch()
        openQuickTrack()
        quickTrackSearch.typeText("Quarterly report")
        let create = element("quick-track.create")
        waitUntil("The create row is highlighted") { create.exists && (create.value as? String) == "Highlighted" }
        app.typeKey(.return, modifierFlags: [])
        waitForQuickTrackToClose()
        waitUntil("The new task exists") { ((try? self.fixture.tasks()) ?? []).contains { $0.name == "Quarterly report" } }
        let created = try XCTUnwrap(try fixture.tasks().first { $0.name == "Quarterly report" })
        assertRunning(created)
    }

    func testRejectedNameKeepsTheDialogOpenWithTheError() throws {
        _ = try fixture.create("Planning")
        launch()
        openQuickTrack()
        let name = String(repeating: "x", count: 257)
        quickTrackSearch.typeText(name)
        XCTAssertTrue(element("quick-track.create").waitForExistence(timeout: timeout))
        app.typeKey(.return, modifierFlags: [])
        let status = element("quick-track.status")
        waitUntil("The dialog shows the rejected name") {
            status.exists && (status.label + (status.value as? String ?? "")).contains("256")
        }
        XCTAssertEqual(quickTrackSearch.value as? String, name)
        XCTAssertEqual(try fixture.tasks().count, 1)
    }
}

final class ServerQuickTrackUITests: QuickTrackUITests {
    override var fixtureSource: TrackerFixture.Source { .server }
}
