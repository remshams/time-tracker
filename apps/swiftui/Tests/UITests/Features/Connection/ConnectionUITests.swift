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

    func testEachDataSourceRemembersItsLastTrackedTask() throws {
        let localTask = try fixture.create("Local remembered task")
        let remote = try TrackerFixture(source: .server)
        addTeardownBlock { try remote.cleanup() }
        let serverTask = try remote.create("Server remembered task")
        launch()
        trackAndStop(localTask, in: fixture)

        openConnectionSettings()
        chooseConnection("Server", endpoint: remote.serverURL!)
        app.buttons["connection.connect"].click()
        assertConnectionStatus("Connected")
        closeConnectionSettings()
        trackAndStop(serverTask, in: remote)

        openConnectionSettings()
        chooseConnection("Local database")
        app.buttons["connection.connect"].click()
        assertConnectionStatus("Local database")
        closeConnectionSettings()
        relaunch()
        assertConnectionStatus("Local database")
        statusButton.click()
        assertRunning(localTask)
    }

    private func trackAndStop(_ task: FixtureTask, in source: TrackerFixture) {
        select(task)
        app.buttons["Start tracking"].click()
        waitUntil("\(task.name) runs") { (try? source.activeWorklog())?.taskID == task.id }
        app.buttons["Stop tracking"].click()
        waitUntil("\(task.name) stops") {
            do { return try source.activeWorklog() == nil } catch { return false }
        }
    }
}
