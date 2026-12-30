import XCTest

final class ConnectionUITests: TrackerUITestCase {
    func testTestingServerDoesNotAdoptItAndConnectingPersistsAfterRelaunch() throws {
        let local = try fixture.create("Local planning")
        let remote = try TrackerFixture(source: .server)
        addTeardownBlock { try remote.cleanup() }
        let serverTask = try remote.create("Server planning")
        let proxy = try remote.enableProxy()
        launch()
        XCTAssertTrue(element("task-sidebar.task.\(local.id)").waitForExistence(timeout: timeout))
        openConnectionSettings()
        chooseConnection("Server", endpoint: remote.serverURL!)
        app.buttons["connection.test"].click()
        waitUntil("Test succeeds without adopting server") {
            self.elementText("connection.result").contains("Connection succeeded.")
        }
        XCTAssertTrue(element("task-sidebar.task.\(local.id)").exists)
        XCTAssertFalse(element("task-sidebar.task.\(serverTask.id)").exists)
        let testRequests = try proxy.requests()
        XCTAssertFalse(testRequests.isEmpty)
        XCTAssertTrue(testRequests.allSatisfy { $0.method == "GET" && $0.path == "/v1/health" })
        app.buttons["connection.connect"].click()
        waitUntil("Connect finishes") { self.elementText("connection.result").contains("Connected.") }
        closeConnectionSettings()
        XCTAssertTrue(element("task-sidebar.task.\(serverTask.id)").waitForExistence(timeout: timeout))
        XCTAssertFalse(element("task-sidebar.task.\(local.id)").exists)
        app.terminate()
        launch()
        assertConnectionStatus("Connected")
        XCTAssertTrue(element("task-sidebar.task.\(serverTask.id)").exists)
        XCTAssertEqual(try fixture.tasks().map(\.id), [local.id])
        XCTAssertEqual(try remote.tasks().map(\.id), [serverTask.id])
    }

    func testAFailedConnectKeepsTheLocalDatabaseInUse() throws {
        let local = try fixture.create("Local task")
        launch()
        openConnectionSettings()
        chooseConnection("Server", endpoint: "http://127.0.0.1:\(try TrackerFixture.availablePort())")
        app.buttons["connection.connect"].click()
        waitUntil("The unreachable server reports a failure") {
            self.element("connection.result").exists && self.app.buttons["connection.connect"].isEnabled
        }
        XCTAssertFalse(elementText("connection.result").contains("Connected."))
        closeConnectionSettings()
        assertConnectionStatus("Local database")
        select(local)
        app.buttons["Start tracking"].click()
        assertRunning(local)
    }

    func testACorrectedServerAddressCanBeTypedAfterAFailedConnect() throws {
        let remote = try TrackerFixture(source: .server)
        addTeardownBlock { try remote.cleanup() }
        launch()
        openConnectionSettings()
        chooseConnection("Server", endpoint: "http://127.0.0.1:\(try TrackerFixture.availablePort())")
        app.typeKey(.return, modifierFlags: [])
        waitForText("connection.result", containing: "Connection unchanged")
        XCTAssertTrue(element("connection.result").isHittable, "The result shows without scrolling.")
        app.typeKey("a", modifierFlags: .command)
        app.typeText(remote.serverURL!)
        app.typeKey(.return, modifierFlags: [])
        waitForText("connection.result", containing: "Connected.")
    }

    /// Connecting replaces the selected task in the detail pane. A sheet that belongs to the pane would open again then
    /// and bring the tracker window in front of Settings.
    func testConnectingWithAnOpenDialogKeepsSettingsInFront() throws {
        let local = try fixture.create("Local task")
        let remote = try TrackerFixture(source: .server)
        addTeardownBlock { try remote.cleanup() }
        launch()
        select(local)
        openCreation()
        app.textFields["task-name.input"].typeText("Draft")
        openConnectionSettings()
        chooseConnection("Server", endpoint: remote.serverURL!)
        app.buttons["connection.connect"].click()
        waitUntil("Connect finishes") { self.elementText("connection.result").contains("Connected.") }
        XCTAssertFalse(taskRow(local).exists)
        // Command-W closes the window in front.
        app.typeKey("w", modifierFlags: .command)
        waitUntil("Settings was in front and closes") { !self.element("connection.connect").exists }
        XCTAssertEqual(app.textFields["task-name.input"].value as? String, "Draft")
    }

    func testDataSourcesDoNotShareTheirLastTrackedTask() throws {
        let localTask = try fixture.create("Local remembered task")
        try completedToday(localTask)
        let remote = try TrackerFixture(source: .server)
        addTeardownBlock { try remote.cleanup() }
        // The running timer makes the app remember the server's task when it connects.
        _ = try remote.start(remote.create("Server remembered task"))
        launch()
        openConnectionSettings()
        chooseConnection("Server", endpoint: remote.serverURL!)
        app.buttons["connection.connect"].click()
        assertConnectionStatus("Connected")
        waitUntil("Connect is available again") { self.app.buttons["connection.connect"].isEnabled }
        chooseConnection("Local database")
        app.buttons["connection.connect"].click()
        assertConnectionStatus("Local database")
        closeConnectionSettings()
        relaunch()
        assertConnectionStatus("Local database")
        statusButton.click()
        assertRunning(localTask)
    }
}
