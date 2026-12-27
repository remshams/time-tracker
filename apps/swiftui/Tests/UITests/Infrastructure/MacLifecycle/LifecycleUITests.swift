import AppKit
import XCTest

@MainActor
private extension TrackerUITestCase {
    /// Waits until the app has recorded the paused task and shows the stopped timer.
    /// Unlocking earlier would not resume, because the pause result has not arrived yet.
    func waitForScreenLockPause() {
        waitUntil("The app records the screen-lock pause") {
            self.app.staticTexts["Paused while screen is locked"].exists
                && self.statusButton.label.hasPrefix("Stopped.")
        }
    }

    func postScreenEvent(_ event: String) {
        DistributedNotificationCenter.default().postNotificationName(
            Notification.Name("\(fixture.defaultsSuite).\(event)"), object: nil,
            userInfo: nil, deliverImmediately: true
        )
    }
}

@MainActor
final class LifecycleUITests: TrackerUITestCase {
    func testControlledScreenNotificationsPauseAndResumeSameTask() throws {
        let task = try fixture.create("Lock notification task")
        launch()
        openSettings()
        element("tracking.pause-on-lock").click()
        showTrackerWindow()
        select(task)
        app.buttons["Start tracking"].click()
        assertRunning(task)
        waitUntil("The app has applied the start result") {
            self.app.buttons["Stop tracking"].exists && self.app.buttons["Stop tracking"].isEnabled
        }
        let original = try XCTUnwrap(fixture.activeWorklog())
        postScreenEvent("lock")
        assertStopped()
        waitForScreenLockPause()
        let stopped = try XCTUnwrap(fixture.worklogs(task).first { $0.id == original.id })
        XCTAssertEqual(stopped.start, original.start)
        XCTAssertNotNil(stopped.end)
        postScreenEvent("unlock")
        assertRunning(task)
        XCTAssertNotEqual(try fixture.activeWorklog()?.id, original.id)
    }

    func testControlledScreenNotificationsDoNotPauseWhenPreferenceDisabled() throws {
        let task = try fixture.create("Manual tracking task")
        _ = try fixture.start(task)
        launch()
        let original = try XCTUnwrap(fixture.activeWorklog())
        // Without polling, only waking up shows the new task. The app handles its notifications in order, so by then it
        // has handled the lock and the unlock.
        postScreenEvent("sleep")
        let added = try fixture.create("Created during controlled sleep")
        postScreenEvent("lock")
        postScreenEvent("unlock")
        postScreenEvent("wake")
        XCTAssertTrue(taskRow(added).waitForExistence(timeout: timeout))
        XCTAssertEqual(try fixture.activeWorklog(), original)
    }

    func testMinimizeHideAndReopenRefreshExternalChangesWithoutStoppingTimer() throws {
        let task = try fixture.create("Visible task")
        _ = try fixture.start(task)
        launch()
        let original = try XCTUnwrap(fixture.activeWorklog())
        trackerWindow.buttons[XCUIIdentifierMinimizeWindow].click()
        let added = try fixture.create("Created while minimized")
        showTrackerWindow()
        XCTAssertTrue(taskRow(added).waitForExistence(timeout: timeout))
        app.typeKey("h", modifierFlags: .command)
        waitUntil("Command H hides the app") { self.app.state == .runningBackground }
        let hidden = try fixture.create("Created while hidden")
        showTrackerWindow()
        XCTAssertTrue(taskRow(hidden).waitForExistence(timeout: timeout))
        XCTAssertEqual(try fixture.activeWorklog(), original)
    }

    func testOpenedAndReopenedWindowFocusesTheTaskListAndNotAHeaderButton() throws {
        let latest = try fixture.create("Latest task")
        let older = try fixture.create("Older task")
        // The sidebar lists the task with the latest worklog first, and the app selects it.
        _ = try fixture.completed(latest, start: Date().addingTimeInterval(-120), end: Date().addingTimeInterval(-60))
        // Only with keyboard navigation can a button take the focus of a reopened window.
        try enableButtonKeyboardNavigation()
        launch()
        assertArrowKey(.downArrow, movesTheSelectionFrom: latest, to: older)
        trackerWindow.buttons[XCUIIdentifierCloseWindow].click()
        waitUntil("Closing the window removes the visible UI") { !self.trackerWindow.exists }
        try reopenFromDock()
        assertArrowKey(.upArrow, movesTheSelectionFrom: older, to: latest)
        // A keyboard user still reaches the button, which then shows the focus ring.
        let edit = app.buttons["Edit task name"]
        for _ in 0..<12 {
            if hasKeyboardFocus(edit) { break }
            app.typeKey(.tab, modifierFlags: [])
        }
        XCTAssertTrue(hasKeyboardFocus(edit), "Tab reaches the header's button.")
    }

    private func assertArrowKey(_ key: XCUIKeyboardKey, movesTheSelectionFrom selected: FixtureTask,
                                to next: FixtureTask, file: StaticString = #filePath, line: UInt = #line) {
        waitUntil("The window shows the selected task", file: file, line: line) {
            self.element("task-details.task.\(selected.id)").exists
        }
        app.typeKey(key, modifierFlags: [])
        waitUntil("The task list has focus, so the arrow key moves the selection", file: file, line: line) {
            self.element("task-details.task.\(next.id)").exists
        }
    }

    /// Opens the app's bundle again, which sends the running app the same reopen event as a click on its Dock icon.
    /// The Dock itself can show the icon of an installed copy too.
    private func reopenFromDock() throws {
        let bundle = Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent("TimeTracker.app")
        XCTAssertTrue(NSWorkspace.shared.open(bundle))
        XCTAssertTrue(trackerWindow.waitForExistence(timeout: timeout))
    }
}

@MainActor
final class ServerLifecycleUITests: TrackerUITestCase {
    override var fixtureSource: TrackerFixture.Source { .server }

    func testUnlockDoesNotReplaceTimerStartedByAnotherClient() throws {
        let first = try fixture.create("Paused task")
        let second = try fixture.create("Other client task")
        let proxy = try fixture.enableProxy()
        launch()
        openSettings()
        element("tracking.pause-on-lock").click()
        showTrackerWindow()
        select(first)
        app.buttons["Start tracking"].click()
        assertRunning(first)
        waitUntil("The app has applied the start result") {
            self.app.buttons["Stop tracking"].exists && self.app.buttons["Stop tracking"].isEnabled
        }
        postScreenEvent("lock")
        assertStopped()
        waitForScreenLockPause()
        // Keep the app's confirmed state idle until Unlock captures the paused task.
        try proxy.arm(method: "GET", path: "/v1/state/daily-overview", mode: .holdAfter)
        _ = try proxy.waitForHeldRequest()
        let external = try fixture.start(second)
        postScreenEvent("unlock")
        try proxy.release()
        waitUntil("Unlock reloads the other client's timer") {
            self.statusButton.label == "Tracking: \(second.name)"
        }
        dismissTrackingFailure(containing: "changed")
        XCTAssertEqual(try fixture.activeWorklog(), external)
    }

    /// Presenting the error's alert would open the closed window and close Quick Track.
    func testFailedStartsLeaveTheClosedWindowClosedAndTheAlertWaitsForIt() throws {
        let task = try fixture.create("Refused task")
        // The status item starts the task with the latest worklog.
        _ = try fixture.completed(task, start: Date().addingTimeInterval(-120), end: Date().addingTimeInterval(-60))
        let proxy = try fixture.enableProxy()
        launch()
        waitUntil("The app has loaded the task") { self.taskRow(task).exists }
        trackerWindow.buttons[XCUIIdentifierCloseWindow].click()
        waitUntil("Closing the window removes the visible UI") { !self.trackerWindow.exists }
        let message = "Could not confirm the change"

        openQuickTrack()
        quickTrackSearch.typeText("refused")
        let row = quickTrackRow(task)
        waitUntil("The task is highlighted") { row.exists && (row.value as? String) == "Highlighted" }
        try proxy.arm(method: "PUT", path: "/v1/tracking", mode: .fail)
        app.typeKey(.return, modifierFlags: [])
        let status = element("quick-track.status")
        waitUntil("Quick Track shows the failed start") {
            status.exists && (status.label + (status.value as? String ?? "")).contains(message)
        }
        XCTAssertFalse(trackerWindow.exists, "The failed start opened the closed window.")
        app.typeKey(" ", modifierFlags: [.control, .option])
        waitForQuickTrackToClose()

        try proxy.arm(method: "PUT", path: "/v1/tracking", mode: .fail)
        statusButton.click()
        waitUntil("The app sent the second start") {
            ((try? proxy.requests(method: "PUT", path: "/v1/tracking").count) ?? 0) == 2
        }
        let error = app.menuItems.matching(NSPredicate(format: "title CONTAINS %@", message)).firstMatch
        // An open menu doesn't add the error, so open it again if it was faster than the app's reload.
        for _ in 0..<3 {
            openStatusMenu()
            if error.waitForExistence(timeout: 2) { break }
            dismissStatusMenu()
        }
        XCTAssertTrue(error.exists, "The menu shows the failed start.")
        XCTAssertFalse(trackerWindow.exists, "The failed start opened the closed window.")
        dismissStatusMenu()
        showTrackerViaShortcut()
        dismissTrackingFailure(containing: message)
        assertStopped()
    }

    func testHiddenWindowUsesBackgroundPollingAndReopenRefreshes() throws {
        let task = try fixture.create("Polling task")
        _ = try fixture.start(task)
        let proxy = try fixture.enableProxy()
        launch()
        select(task)
        trackerWindow.buttons[XCUIIdentifierCloseWindow].click()
        waitUntil("Closing the window removes the visible UI") { !self.trackerWindow.exists }
        let baseline = try proxy.requests(method: "GET", path: "/v1/state/daily-overview").count
        let deadline = Date().addingTimeInterval(6)
        // fixed-wait: a visible window polls every five seconds, and the test shows that no poll comes in that time.
        waitUntil("A visible polling interval passes while the window is closed") { Date() >= deadline }
        XCTAssertEqual(try proxy.requests(method: "GET", path: "/v1/state/daily-overview").count, baseline)
        let added = try fixture.create("Added while the window was closed")
        showTrackerViaShortcut()
        XCTAssertTrue(taskRow(added).waitForExistence(timeout: timeout))
        XCTAssertGreaterThan(try proxy.requests(method: "GET", path: "/v1/state/daily-overview").count, baseline)
    }

    func testControlledSleepSuspendsPollingAndWakeRefreshesWithoutStoppingTimer() throws {
        let task = try fixture.create("Sleep notification task")
        let original = try fixture.start(task)
        let proxy = try fixture.enableProxy()
        launch()
        postScreenEvent("sleep")
        let delivery = Date().addingTimeInterval(1)
        // fixed-wait: nothing outside the app shows that it handled the sleep notification.
        waitUntil("The controlled sleep notification is delivered") { Date() >= delivery }
        let baseline = try proxy.requests(method: "GET", path: "/v1/state/daily-overview").count
        let added = try fixture.create("Created during controlled sleep")
        let deadline = Date().addingTimeInterval(6)
        // fixed-wait: an awake app polls every five seconds, and the test shows that no poll comes in that time.
        waitUntil("A visible polling interval passes during controlled sleep") { Date() >= deadline }
        XCTAssertEqual(try proxy.requests(method: "GET", path: "/v1/state/daily-overview").count, baseline)
        postScreenEvent("wake")
        XCTAssertTrue(taskRow(added).waitForExistence(timeout: timeout))
        XCTAssertGreaterThan(try proxy.requests(method: "GET", path: "/v1/state/daily-overview").count, baseline)
        XCTAssertEqual(try fixture.activeWorklog(), original)
    }

    func testDisplayTickUpdatesElapsedWithoutAnHTTPRequest() throws {
        let task = try fixture.create("Display-only tick task")
        _ = try fixture.start(task, at: Date().addingTimeInterval(-60))
        let proxy = try fixture.enableProxy()
        launch()
        select(task)
        // The sidebar shows the running task's total with its seconds, which the display tick advances.
        let elapsed = element("task-sidebar.total.\(task.id)")
        XCTAssertTrue(elapsed.waitForExistence(timeout: timeout))
        try proxy.arm(method: "GET", path: "/v1/state/daily-overview", mode: .holdBefore)
        _ = try proxy.waitForHeldRequest()
        defer { try? proxy.release() }
        let initial = elapsed.value as? String ?? elapsed.label
        let baseline = try proxy.requests().count
        let tick = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            elapsed.exists && (elapsed.value as? String ?? elapsed.label) != initial
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [tick], timeout: 2), .completed)
        XCTAssertEqual(try proxy.requests().count, baseline)
    }
}
