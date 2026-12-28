import XCTest

final class ServerRecoveryUITests: TrackerUITestCase {
    override var fixtureSource: TrackerFixture.Source { .server }

    func testInitialOutageShowsUnavailableAndRetryRecoversWithoutLocalFallback() throws {
        let task = try fixture.create("Server outage task")
        fixture.stopServer()
        launch()
        assertConnectionStatus("Unavailable")
        XCTAssertEqual(element("task-sidebar.unavailable").value as? String, "Unavailable")
        XCTAssertEqual(element("tracking-pill.empty").value as? String, "Unavailable")
        XCTAssertFalse(taskRow(task).exists)
        XCTAssertFalse(app.buttons["New task"].isEnabled)
        XCTAssertTrue(element("worklog-history.error").waitForExistence(timeout: timeout))
        try fixture.startServer()
        app.buttons["connection-summary.retry"].click()
        assertConnectionStatus("Connected")
        select(task)
        XCTAssertTrue(app.buttons["Start tracking"].isEnabled)
    }

    func testLaterOutageRetainsConfirmedTasksAndCachedTotalsAndDisablesWrites() throws {
        let task = try fixture.create("Cached server task")
        let now = Date()
        let log = try fixture.completed(task, start: now.addingTimeInterval(-1800), end: now.addingTimeInterval(-600))
        launch()
        select(task)
        XCTAssertTrue(element("worklog-history.row.\(log.id)").waitForExistence(timeout: timeout))
        fixture.stopServer()
        assertConnectionStatus("Unavailable")
        XCTAssertTrue(taskRow(task).exists)
        XCTAssertTrue(app.staticTexts["Today, cached"].exists)
        XCTAssertFalse(app.buttons["Start tracking"].isEnabled)
        openStatusMenu()
        menuTask(task).hover()
        let copy = menuTask(task).menuItems["Copy task name"]
        waitUntil("The menu still offers to copy the cached task") { copy.exists && copy.isHittable && copy.isEnabled }
        XCTAssertFalse(menuTask(task).menuItems["Start tracking"].isEnabled)
        dismissStatusMenu()
        try fixture.startServer()
        app.buttons["connection-summary.retry"].click()
        assertConnectionStatus("Connected")
        XCTAssertEqual(try fixture.tasks().map(\.id), [task.id])
        XCTAssertEqual(try fixture.worklogs(task), [log])
        XCTAssertTrue(app.buttons["Start tracking"].isEnabled)
    }
}
