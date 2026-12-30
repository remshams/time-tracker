import AppKit
import XCTest

@MainActor
private extension TrackerUITestCase {
    func assertClipboard(_ expected: String, file: StaticString = #filePath, line: UInt = #line) {
        let expectation = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            NSPasteboard.general.string(forType: .string) == expected
        }, object: nil)
        let result = XCTWaiter.wait(for: [expectation], timeout: timeout)
        let actual = NSPasteboard.general.string(forType: .string)
        XCTAssertEqual(result, .completed,
                       "Expected clipboard: \(expected); actual: \(actual ?? "<empty>")", file: file, line: line)
        XCTAssertEqual(actual, expected, file: file, line: line)
    }
}

@MainActor
final class MenuBarUITests: TrackerUITestCase {
    func testRightClickControlClickAndShortcutOpenMenuAndEscapeDismisses() throws {
        _ = try fixture.create("Planning")
        launch()
        XCTAssertTrue(statusButton.waitForExistence(timeout: timeout))
        statusButton.rightClick()
        XCTAssertTrue(app.menuItems["Open Time Tracker"].waitForExistence(timeout: timeout))
        dismissStatusMenu()
        XCUIElement.perform(withKeyModifiers: .control) { statusButton.click() }
        XCTAssertTrue(app.menuItems["Open Time Tracker"].waitForExistence(timeout: timeout))
        dismissStatusMenu()
        openStatusMenu()
        app.typeKey("t", modifierFlags: [.control, .option])
        waitUntil("The shortcut toggles the menu closed") { !self.app.menuItems["Open Time Tracker"].exists }
        openStatusMenu()
        dismissStatusMenu()
    }

    func testQuickTrackShortcutDoesNothingWhileTheMenuIsOpen() throws {
        _ = try fixture.create("Planning")
        launch()
        openStatusMenu()
        // Space alone would choose the highlighted item.
        app.typeKey(.downArrow, modifierFlags: [])
        app.typeKey(" ", modifierFlags: [.control, .option])
        app.typeKey("t", modifierFlags: [.control, .option])
        waitUntil("The Open menu shortcut still closes the menu") { !self.app.menuItems["Open Time Tracker"].exists }
        // If the shortcut from before still opened Quick Track now, this one would close it.
        openQuickTrack()
        quickTrackSearch.typeText("plan")
        waitUntil("Quick Track stays open") { self.quickTrackSearch.value as? String == "plan" }
    }

    func testShortcutOpensMenuOverAnotherAppWithoutActivatingTimeTracker() throws {
        let task = try fixture.create("Background task")
        launch()
        XCTAssertTrue(trackerWindow.waitForExistence(timeout: timeout))
        let finder = XCUIApplication(bundleIdentifier: "com.apple.finder")
        finder.activate()
        waitUntil("Finder comes to the front") { self.app.state == .runningBackground }
        let assertFinderStaysFrontmost: (String) -> Void = { step in
            XCTAssertEqual(self.app.state, .runningBackground, "Time Tracker stays behind Finder: \(step)")
            XCTAssertEqual(finder.state, .runningForeground, "Finder stays frontmost: \(step)")
        }

        openStatusMenu(from: finder)
        assertFinderStaysFrontmost("menu open")
        finder.typeKey(.downArrow, modifierFlags: [])
        finder.typeKey(.rightArrow, modifierFlags: [])
        XCTAssertTrue(menuTask(task).waitForExistence(timeout: timeout))
        finder.typeKey(.rightArrow, modifierFlags: [])
        finder.typeKey(.return, modifierFlags: [])
        assertRunning(task)
        assertFinderStaysFrontmost("after starting from the keyboard")
        // The menu is built when it opens. Wait until the app has reloaded after the start, so the next menu lists
        // the task under Today with Stop tracking enabled.
        let stop = app.buttons["Stop tracking"]
        waitUntil("The start request finishes") { stop.exists && stop.isEnabled }

        // Only keys go through Finder: XCUITest activates Time Tracker before it clicks or hovers one of its elements.
        withRestoredClipboard {
            openStatusMenu(from: finder)
            // The running task row, its Stop tracking item, then Copy task name.
            for key in [XCUIKeyboardKey.downArrow, .rightArrow, .downArrow, .return] {
                finder.typeKey(key, modifierFlags: [])
            }
            assertClipboard(task.name)
        }
        assertFinderStaysFrontmost("after copying from the keyboard")

        openStatusMenu(from: finder)
        finder.typeKey("t", modifierFlags: [.control, .option])
        waitUntil("The shortcut toggles the menu closed") { !self.app.menuItems["Open Time Tracker"].exists }
        assertFinderStaysFrontmost("after closing with the shortcut")

        openStatusMenu(from: finder)
        // Up from the top selects Quit Time Tracker, and the next Up selects Open Time Tracker.
        for key in [XCUIKeyboardKey.upArrow, .upArrow, .return] {
            finder.typeKey(key, modifierFlags: [])
        }
        waitUntil("Open Time Tracker brings the app forward") { self.app.state == .runningForeground }
    }

    func testPrimaryClickWithoutLastTaskOpensMenuAndOutsideClickDismisses() throws {
        _ = try fixture.create("Planning")
        launch()
        statusButton.click()
        XCTAssertTrue(app.menuItems["Open Time Tracker"].waitForExistence(timeout: timeout))
        trackerWindow.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.6)).click()
        waitUntil("Clicking outside dismisses the menu") { !self.app.menuItems["Open Time Tracker"].exists }
        XCTAssertNil(try fixture.activeWorklog())
    }

    func testTodayRowStartsSwitchesAndStopsWithoutChangingWindowSelection() throws {
        let selected = try fixture.create("Selected task")
        let first = try fixture.create("First tracked task")
        let second = try fixture.create("Second tracked task")
        try completedToday(first)
        try completedToday(second)
        launch()
        select(selected)
        openStatusMenu()
        menuTask(first).click()
        assertRunning(first)
        let initial = try XCTUnwrap(fixture.activeWorklog())
        openStatusMenu()
        menuTask(second).click()
        assertRunning(second)
        let replacement = try XCTUnwrap(fixture.activeWorklog())
        let stopped = try XCTUnwrap(fixture.worklogs(first).first { $0.id == initial.id })
        XCTAssertEqual(stopped.end, replacement.start)
        openStatusMenu()
        menuTask(second).click()
        assertStopped()
        XCTAssertEqual(taskDetailsNameText, selected.name)
    }

    func testTaskOrderSettingReordersSidebarAndStartTrackingAndPersists() throws {
        let day: TimeInterval = 86_400
        let now = Date()
        let oldest = try fixture.create("Oldest logged task", at: now.addingTimeInterval(-5 * day))
        let newest = try fixture.create("Newest logged task", at: now.addingTimeInterval(-5 * day))
        let middle = try fixture.create("Middle logged task", at: now.addingTimeInterval(-5 * day))
        let unlogged = try fixture.create("Another unlogged task", at: now.addingTimeInterval(-5 * day))
        for (task, daysAgo) in [(oldest, 4.0), (newest, 2.0), (middle, 3.0)] {
            let start = now.addingTimeInterval(-daysAgo * day)
            _ = try fixture.completed(task, start: start, end: start.addingTimeInterval(600))
        }
        let tasks = [oldest, newest, middle, unlogged]
        launch()
        waitForSidebarOrder([newest, middle, oldest, unlogged])
        chooseTaskOrder("Least recently logged first")
        waitForSidebarOrder([oldest, middle, newest, unlogged])
        XCTAssertEqual(startTrackingOrder(tasks), [oldest, middle, newest, unlogged].map(\.name))
        relaunch()
        waitForSidebarOrder([oldest, middle, newest, unlogged])
        openSettings()
        XCTAssertEqual(element("settings.task-order").value as? String, "Least recently logged first")
    }

    func testPrimaryClickStopsAndRestartsRememberedTaskAcrossRelaunch() throws {
        let now = Date()
        let task = try fixture.create("Remembered task", at: now.addingTimeInterval(-7_200))
        let other = try fixture.create("Task with a later start", at: now.addingTimeInterval(-7_200))
        _ = try fixture.completed(other, start: now.addingTimeInterval(-600), end: now.addingTimeInterval(-300))
        _ = try fixture.start(task, at: now.addingTimeInterval(-3_600))
        launch()
        assertRunning(task)
        let first = try XCTUnwrap(fixture.activeWorklog())
        statusButton.click()
        assertStopped()
        relaunch()
        statusButton.click()
        assertRunning(task)
        XCTAssertNotEqual(try fixture.activeWorklog()?.id, first.id)
    }

    func testClipboardCopiesNameExactAndRoundedCompletedTime() throws {
        let task = try fixture.create("Clipboard task")
        try completedToday(task)
        let exact = try exactTodayDuration(task)
        launch()
        withRestoredClipboard {
            for (action, expected) in [(MenuCopyAction.copyName, task.name), (.copyExact, exact),
                                       (.copyRounded, "0m")] {
                openStatusMenu()
                copyFromMenu(action, task: task)
                assertClipboard(expected)
            }
        }
    }

    func testOpenMenuPreservesTaskFramesAndTargetsWhileTimerTicks() throws {
        let first = try fixture.create("Running task")
        let second = try fixture.create("Completed task")
        try completedToday(second)
        _ = try fixture.start(first)
        launch()
        openStatusMenu()
        let firstFrame = menuTask(first).frame
        let secondFrame = menuTask(second).frame
        let initialRunningLabel = menuTask(first).label
        menuTask(first).hover()
        XCTAssertTrue(menuTask(first).menuItems["Stop tracking"].waitForExistence(timeout: timeout))
        waitUntil("A real display tick changes the running time while the submenu remains open") {
            self.menuTask(first).label != initialRunningLabel
        }
        XCTAssertEqual(menuTask(first).frame, firstFrame)
        XCTAssertEqual(menuTask(second).frame, secondFrame)
        XCTAssertTrue(menuTask(first).isEnabled)
        menuTask(first).click()
        assertStopped()
    }
}

@MainActor
final class ServerMenuBarUITests: TrackerUITestCase {
    override var fixtureSource: TrackerFixture.Source { .server }

    func testCapturedStopCannotStopReplacementTimerAndReopeningShowsNewTask() throws {
        let first = try fixture.create("Captured timer")
        let second = try fixture.create("Replacement timer")
        _ = try fixture.start(first)
        let proxy = try fixture.enableProxy()
        launch()
        try proxy.arm(method: "GET", path: "/v1/state/daily-overview", mode: .holdBefore)
        openStatusMenu()
        menuTask(first).hover()
        XCTAssertTrue(menuTask(first).menuItems["Stop tracking"].waitForExistence(timeout: timeout))
        try proxy.waitForHeldRequest()
        let replacement = try fixture.start(second)
        let baseline = try proxy.requests(method: "PUT", path: "/v1/tracking").count
        try proxy.release()
        waitUntil("The open menu receives the replacement timer") {
            self.taskRow(second).descendants(matching: .any)
                .matching(identifier: "tracking.active-task").firstMatch.exists
        }
        XCTAssertEqual(statusButton.label, "Tracking: \(first.name)")
        menuTask(first).hover()
        let stop = menuTask(first).menuItems["Stop tracking"]
        waitUntil("The captured Stop action is reachable") { stop.exists && stop.isHittable }
        stop.click()
        XCTAssertEqual(try fixture.activeWorklog(), replacement)
        XCTAssertEqual(try proxy.requests(method: "PUT", path: "/v1/tracking").count, baseline)
        openStatusMenu()
        XCTAssertTrue(menuTask(second).waitForExistence(timeout: timeout))
        XCTAssertTrue(menuTask(second).label.hasSuffix(", tracking"))
        dismissStatusMenu()
    }
}
