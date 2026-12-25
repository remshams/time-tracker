import XCTest

/// macOS shows one sheet per window. The context menus and Start tracking open without an open-dialog check, so these
/// tests show that an attached sheet or alert blocks them and keeps the window open.
@MainActor
final class OpenDialogUITests: TrackerUITestCase {
    // The alert needs a rejected tracking command, and only the proxy can hold that command for a competing client.
    override var fixtureSource: TrackerFixture.Source { .server }

    private struct MenuEntry {
        let name: String
        let target: XCUICoordinate
        let item: String
    }

    func testOpenSheetBlocksTaskAndWorklogMenus() throws {
        let (task, log) = try seedTaskWithCompletedWorklog()
        launch()
        select(task)
        let entries = menuEntries(task: task, log: log)
        assertMenusOpenWithoutDialog(entries)

        openCreation()
        XCTAssertEqual(openDialogCount, 1)
        for entry in entries {
            attemptToOpen(entry)
            XCTAssertTrue(element("task-name.input").exists, "\(entry.name) replaced the open sheet.")
        }

        app.buttons["task-name.cancel"].click()
        assertNoDialogRemains()
    }

    /// Start tracking checks only whether tracking can start, so only the window can block it.
    func testOpenSheetBlocksToolbarButtons() throws {
        let task = try fixture.create("Toolbar target")
        launch()
        select(task)
        let start = app.buttons["Start tracking"]
        waitUntil("Start tracking becomes available") { start.exists && start.isEnabled }
        let target = start.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))

        openCreation()
        XCTAssertFalse(
            openDialogElements.contains { $0.frame.contains(target.screenPoint) },
            "Start tracking lies under the sheet, so this click cannot reach it.")
        target.click()
        // The app handles clicks in order, so once Cancel has closed the sheet, the click behind it had its effect.
        app.buttons["task-name.cancel"].click()
        assertNoDialogRemains()
        waitUntil("Start tracking is still available") { start.exists && start.isEnabled }
        XCTAssertNil(try fixture.activeWorklog(), "Tracking started behind the sheet.")

        // The same click starts tracking without a sheet, or the blocked click proves nothing.
        target.click()
        XCTAssertTrue(app.buttons["Stop tracking"].waitForExistence(timeout: timeout))
    }

    func testOpenSheetKeepsTheTrackerWindowOpen() throws {
        launch()
        let window = app.windows.containing(.button, identifier: "bulk-archive.open").firstMatch
        XCTAssertTrue(window.waitForExistence(timeout: timeout))
        openCreation()

        window.buttons[XCUIIdentifierCloseWindow].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()
        // A closed window takes the sheet along, so check it before the steps that need the sheet.
        XCTAssertTrue(window.exists, "The close button closed the window behind the sheet.")
        // The app handles input in order, so text that reaches the sheet shows that the click before it had its effect.
        let name = app.textFields["task-name.input"]
        name.typeText("a")
        waitUntil("The sheet takes text after the click") { name.exists && name.value as? String == "a" }
        XCTAssertTrue(window.exists, "The close button closed the window behind the sheet.")

        app.typeKey("w", modifierFlags: .command)
        // Command-W may close the sheet, but not the window behind it.
        let cancel = app.buttons["task-name.cancel"]
        if cancel.exists { cancel.click() }
        waitUntil("The sheet closes") { self.openDialogCount == 0 }
        XCTAssertTrue(window.exists, "The window behind the sheet closed.")
        assertNoDialogRemains()
    }

    func testTrackingFailureAlertBlocksTaskAndWorklogMenus() throws {
        let (task, log) = try seedTaskWithCompletedWorklog()
        let competing = try fixture.create("Competing timer")
        let proxy = try fixture.enableProxy()
        launch()
        select(task)
        let entries = menuEntries(task: task, log: log)
        assertMenusOpenWithoutDialog(entries)

        try proxy.arm([
            .init(method: "GET", path: "/v1/state/daily-overview", mode: .holdAfter),
            .init(method: "PUT", path: "/v1/tracking", mode: .holdBefore),
        ])
        _ = try proxy.waitForHeldRequest()
        app.buttons["Start tracking"].click()
        try proxy.release()
        // Hold the start before the server sees it while the competing client starts a timer.
        _ = try proxy.waitForHeldRequest()
        _ = try fixture.start(competing)
        try proxy.release()

        let title = app.staticTexts["Could not change tracking"]
        waitUntil("The tracking failure alert appears") { title.exists }
        XCTAssertEqual(openDialogCount, 1)
        for entry in entries {
            attemptToOpen(entry)
            XCTAssertTrue(title.exists, "\(entry.name) replaced the open alert.")
            XCTAssertFalse(element("task-name.input").exists, "\(entry.name) opened the rename editor.")
        }

        let window = app.windows.containing(.button, identifier: "bulk-archive.open").firstMatch
        window.buttons[XCUIIdentifierCloseWindow].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()
        // A closed window takes the alert along, so check it before the steps that need the alert.
        XCTAssertTrue(window.exists, "The close button closed the window behind the alert.")
        // The app handles clicks in order, so once OK has closed the alert, the click before it had its effect.
        dismissTrackingFailure(containing: "changed")
        waitUntil("The alert closes") { self.openDialogCount == 0 }
        XCTAssertTrue(window.exists, "The close button closed the window behind the alert.")
        assertNoDialogRemains()
    }

    private func seedTaskWithCompletedWorklog() throws -> (FixtureTask, FixtureWorklog) {
        let task = try fixture.create("Menu target")
        let log = try fixture.completed(
            task, start: Date().addingTimeInterval(-3600), end: Date().addingTimeInterval(-1800))
        return (task, log)
    }

    /// The worklog target sits on the row's duration at its trailing end, because a sheet opens over the middle of the
    /// window.
    private func menuEntries(task: FixtureTask, log: FixtureWorklog) -> [MenuEntry] {
        let center = CGVector(dx: 0.5, dy: 0.5)
        let row = element("worklog-history.row.\(log.id)")
        XCTAssertTrue(row.waitForExistence(timeout: timeout))
        return [
            MenuEntry(
                name: "The task context menu", target: taskRow(task).coordinate(withNormalizedOffset: center),
                item: "Edit name"),
            // The list's empty area below the rows has its own menu without a task.
            MenuEntry(
                name: "The task list menu",
                target: element("task-sidebar.list").coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.9)),
                item: "New task"),
            MenuEntry(
                name: "The worklog context menu",
                target: row.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)),
                item: "Edit times..."),
        ]
    }

    /// The same clicks must open each menu while no dialog shows, or the blocked attempts prove nothing.
    private func assertMenusOpenWithoutDialog(_ entries: [MenuEntry]) {
        XCTAssertEqual(openDialogCount, 0)
        for entry in entries {
            entry.target.rightClick()
            let item = app.menuItems[entry.item]
            XCTAssertTrue(item.waitForExistence(timeout: timeout), "\(entry.name) did not open.")
            app.typeKey(.escape, modifierFlags: [])
            waitUntil("\(entry.name) closes") { !item.exists }
        }
    }

    /// Clicks through coordinates, so XCTest sends the mouse event to the blocked window as a person's click would.
    private func attemptToOpen(_ entry: MenuEntry) {
        XCTAssertFalse(
            openDialogElements.contains { $0.frame.contains(entry.target.screenPoint) },
            "\(entry.name) lies under the dialog, so this click cannot reach it.")
        entry.target.rightClick()
        // fixed-wait: every later event that shows the click was handled would also close the sheet or the alert.
        XCTAssertFalse(
            app.menuItems[entry.item].waitForExistence(timeout: 2), "\(entry.name) opened behind the dialog.")
        XCTAssertEqual(openDialogCount, 1, "\(entry.name) opened a second dialog.")
    }

    /// An editor that opened behind the first dialog would show now. One that never shows would keep the gate claimed
    /// and leave New task disabled.
    private func assertNoDialogRemains() {
        let newTask = app.buttons["New task"]
        waitUntil("All dialogs close and New task returns") { self.openDialogCount == 0 && newTask.isEnabled }
    }

    /// SwiftUI may report an alert as either element type.
    private var openDialogElements: [XCUIElement] {
        app.sheets.allElementsBoundByIndex + app.dialogs.allElementsBoundByIndex
    }

    private var openDialogCount: Int { app.sheets.count + app.dialogs.count }
}
