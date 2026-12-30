import XCTest

final class TrackingUITests: TrackerUITestCase {
    func testStartSwitchAndStopPreserveIdentityAndAtomicBoundary() throws {
        let first = try fixture.create("Implementation")
        let second = try fixture.create("Review")
        launch()
        select(first)
        func indicator(in task: FixtureTask) -> XCUIElement {
            taskRow(task).descendants(matching: .any).matching(identifier: "tracking.active-task").firstMatch
        }
        let start = app.buttons["Start tracking"]
        XCTAssertTrue(start.waitForExistence(timeout: timeout))
        XCTAssertEqual(start.value as? String, first.name)
        start.click()
        let stop = app.buttons["Stop tracking"]
        XCTAssertTrue(stop.waitForExistence(timeout: timeout))
        XCTAssertTrue((stop.value as? String)?.hasPrefix(first.name) == true)
        XCTAssertTrue(indicator(in: first).waitForExistence(timeout: timeout))
        XCTAssertFalse(indicator(in: second).exists)
        let firstLog = try XCTUnwrap(fixture.activeWorklog())
        XCTAssertEqual(firstLog.taskID, first.id)
        XCTAssertTrue(element("worklog-history.row.\(firstLog.id)").waitForExistence(timeout: timeout))
        startTracking(fromContextMenuOf: second)
        assertRunning(second)
        XCTAssertTrue(indicator(in: second).waitForExistence(timeout: timeout))
        waitUntil("The indicator leaves the first task") { !indicator(in: first).exists }
        let secondLog = try XCTUnwrap(fixture.activeWorklog())
        XCTAssertNotEqual(secondLog.id, firstLog.id)
        XCTAssertEqual(secondLog.taskID, second.id)
        let completedFirst = try XCTUnwrap(fixture.worklogs(first).first)
        XCTAssertEqual(completedFirst.id, firstLog.id)
        XCTAssertEqual(completedFirst.start, firstLog.start)
        XCTAssertEqual(completedFirst.end, secondLog.start)
        // The switch leaves the first task selected.
        XCTAssertTrue(element("task-details.task.\(first.id)").exists)
        stop.rightClick()
        let showTask = app.menuItems["Show Task"]
        XCTAssertTrue(showTask.waitForExistence(timeout: timeout))
        showTask.click()
        XCTAssertTrue(element("task-details.task.\(second.id)").waitForExistence(timeout: timeout))
        app.buttons["Stop tracking"].click()
        XCTAssertTrue(app.buttons["Start tracking"].waitForExistence(timeout: timeout))
        XCTAssertNil(try fixture.activeWorklog())
        XCTAssertEqual(try fixture.worklogs(second).count, 1)
        XCTAssertNotNil(try fixture.worklogs(second).first?.end)
    }

    func testQuitLeavesExactRunningWorklogAndRelaunchRestoresIt() throws {
        let task = try fixture.create("Persistent running task")
        launch()
        select(task)
        app.buttons["Start tracking"].click()
        assertRunning(task)
        let worklog = try XCTUnwrap(fixture.activeWorklog())
        app.typeKey("q", modifierFlags: .command)
        waitUntil("Command Q terminates the app") { self.app.state == .notRunning }
        XCTAssertEqual(try fixture.activeWorklog(), worklog)
        launch()
        select(task)
        XCTAssertTrue(app.buttons["Stop tracking"].waitForExistence(timeout: timeout))
        XCTAssertEqual(try fixture.activeWorklog(), worklog)
    }
}
