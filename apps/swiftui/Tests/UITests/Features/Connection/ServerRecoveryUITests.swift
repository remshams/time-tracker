import XCTest

final class ServerRecoveryUITests: ConnectionUITestCase {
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
        try fixture.startServer()
        app.buttons["connection-summary.retry"].click()
        assertConnectionStatus("Connected")
        XCTAssertEqual(try fixture.tasks().map(\.id), [task.id])
        XCTAssertEqual(try fixture.worklogs(task), [log])
        XCTAssertTrue(app.buttons["Start tracking"].isEnabled)
    }

    func testFailedHistoryReadOffersRetryAndRecoversStoredRows() throws {
        let task = try fixture.create("History retry")
        let other = try fixture.create("Other selection")
        let log = try fixture.completed(task, start: Date().addingTimeInterval(-3600), end: Date().addingTimeInterval(-1800))
        let proxy = try fixture.enableProxy()
        launch()
        select(other)
        // A poll that succeeds reloads the history before Retry can. After two failed polls the next one waits ten
        // seconds. The row must show within five seconds of the click, so only Retry can have loaded it.
        let failedPoll = ControlledProxy.Rule(method: "GET", path: "/v1/tasks", mode: .fail)
        try proxy.arm([
            .init(method: "GET", path: "/v1/worklogs?task_id=\(task.id)", mode: .fail), failedPoll, failedPoll,
        ])
        select(task)
        XCTAssertTrue(element("worklog-history.error").waitForExistence(timeout: timeout))
        waitUntil("Two polls fail") {
            (try? proxy.requests(method: "GET", path: "/v1/tasks").filter { $0.status == 503 }.count) == 2
        }
        app.buttons["worklog-history.retry"].click()
        XCTAssertTrue(element("worklog-history.row.\(log.id)").waitForExistence(timeout: 5))
        XCTAssertFalse(element("worklog-history.error").exists)
        XCTAssertEqual(try fixture.worklogs(task), [log])
    }

    func testStartDuringBackgroundReadTargetsClickedTaskAndWritesOnce() throws {
        let first = try fixture.create("Captured start target")
        let second = try fixture.create("Later selection")
        let proxy = try fixture.enableProxy()
        launch()
        select(first)
        try proxy.arm(method: "GET", path: "/v1/state/daily-overview", mode: .holdAfter)
        _ = try proxy.waitForHeldRequest()
        // The start waits behind the held poll in the bridge's serial worker. Keep the hold shorter than the
        // transport's 5 s timeout.
        app.buttons["Start tracking"].click()
        select(second)
        try proxy.release()
        waitUntil("Captured task starts") { (try? self.fixture.activeWorklog())?.taskID == first.id }
        XCTAssertEqual(try proxy.requests(method: "PUT", path: "/v1/tracking").count, 1)
        XCTAssertEqual(taskDetailsNameText, second.name)
    }

    func testCapturedStopCannotStopAnotherClientsReplacementTimer() throws {
        let first = try fixture.create("Original running task")
        let second = try fixture.create("Replacement task")
        let original = try fixture.start(first)
        let proxy = try fixture.enableProxy()
        launch()
        select(first)
        try proxy.arm([
            .init(method: "GET", path: "/v1/state/daily-overview", mode: .holdAfter),
            .init(method: "PUT", path: "/v1/tracking", mode: .holdBefore),
        ])
        _ = try proxy.waitForHeldRequest()
        app.buttons["Stop tracking"].click()
        try proxy.release()
        // Hold the stop before the server sees it while the competing client changes tracking.
        let stop = try proxy.waitForHeldRequest()
        XCTAssertTrue(stop.path.contains("/v1/tracking"))
        let replacement = try fixture.start(second)
        try proxy.release()
        dismissTrackingFailure(containing: "changed")
        waitUntil("The reload shows the replacement timer") {
            self.taskRow(second).descendants(matching: .any).matching(identifier: "tracking.active-task").firstMatch.exists
        }
        XCTAssertEqual(try fixture.activeWorklog(), replacement)
        XCTAssertNotEqual(replacement.id, original.id)
        XCTAssertNotNil(try fixture.worklogs(first).first?.end)
        // The stop goes straight to the server, which rejects it because another timer is active.
        let writes = try proxy.requests(method: "PUT", path: "/v1/tracking")
        XCTAssertEqual(writes.count, 1)
        let write = try XCTUnwrap(writes.first)
        XCTAssertEqual(write.status, 409)
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(write.body.utf8)) as? [String: Any])
        XCTAssertEqual(body["expected_active"] as? String, original.id)
        XCTAssertNil(body["expected_revision"])
    }

    func testUnconfirmedRenameReportsFailureAndReloadShowsCommittedName() throws {
        let task = try fixture.create("Original remote name")
        let running = try fixture.start(task)
        let proxy = try fixture.enableProxy()
        launch()
        openRename(task)
        replaceText(app.textFields["task-name.input"], "Confirmed remote name")
        try proxy.dropWriteResponses(method: "PATCH", path: "/v1/tasks/\(task.id)")
        let baseline = try proxy.requests().count
        app.buttons["task-name.submit"].click()
        waitForText("task-name.error", containing: unconfirmedChangeMessage)
        XCTAssertTrue(app.textFields["task-name.input"].isEnabled)
        XCTAssertEqual(app.textFields["task-name.input"].value as? String, "Confirmed remote name")
        XCTAssertEqual(app.buttons["task-name.submit"].label, "Save")
        XCTAssertTrue(app.buttons["task-name.submit"].isEnabled)
        waitUntil("The reload shows the committed name") { self.taskDetailsNameText == "Confirmed remote name" }
        XCTAssertEqual(try fixture.tasks().first?.name, "Confirmed remote name")
        XCTAssertEqual(try fixture.activeWorklog(), running)
        try assertAcceptedWriteIntent(proxy, method: "PATCH", path: "/v1/tasks/\(task.id)")
        try assertWriteSentWithoutPriorRead(proxy, after: baseline, method: "PATCH", path: "/v1/tasks/\(task.id)")
        app.buttons["task-name.cancel"].click()
    }

    func testDelayedPaginationRefreshesAnInvalidatedCursorWithoutLosingNewestHistory() throws {
        let task = try fixture.create("Invalidated pagination")
        let now = Date()
        var logs: [FixtureWorklog] = []
        for index in 0..<51 {
            let start = now.addingTimeInterval(-Double(53 - index) * 600)
            logs.append(try fixture.completed(task, start: start, end: start.addingTimeInterval(300)))
        }
        let proxy = try fixture.enableProxy()
        launch()
        select(task)
        let older = app.buttons["worklog-history.load-older"]
        let scroll = element("worklog-history.scroll")
        // A button that only peeks out at the bottom edge counts as hittable, but a click at its center misses it.
        func olderIsVisible() -> Bool { older.isHittable && scroll.frame.contains(older.frame) }
        for _ in 0..<30 {
            if olderIsVisible() { break }
            scroll.scroll(byDeltaX: 0, deltaY: -450)
        }
        XCTAssertTrue(olderIsVisible())
        try proxy.arm(method: "GET", path: "/v1/worklogs?task_id=\(task.id)&", mode: .holdBefore)
        older.click()
        _ = try proxy.waitForHeldRequest()
        let added = try fixture.completed(task, start: now.addingTimeInterval(-500), end: now.addingTimeInterval(-200))
        try proxy.release()
        let newest = element("worklog-history.row.\(added.id)")
        for _ in 0..<30 {
            if newest.isHittable { break }
            scroll.scroll(byDeltaX: 0, deltaY: 450)
        }
        XCTAssertTrue(newest.waitForExistence(timeout: timeout))
        XCTAssertFalse(element("worklog-history.error").exists)
        let rows = historyRows.allElementsBoundByIndex.map(\.identifier)
        XCTAssertEqual(rows.count, Set(rows).count)
        XCTAssertEqual(Set(try fixture.worklogs(task).map(\.id)), Set(logs.map(\.id) + [added.id]))
    }

    func testBackgroundTimerChangeShowsConflictInsteadOfApplyingCapturedStart() throws {
        let selected = try fixture.create("Captured idle task")
        let competing = try fixture.create("Competing timer")
        let proxy = try fixture.enableProxy()
        launch()
        select(selected)
        try proxy.arm([
            .init(method: "GET", path: "/v1/state/daily-overview", mode: .holdAfter),
            .init(method: "PUT", path: "/v1/tracking", mode: .holdBefore),
        ])
        _ = try proxy.waitForHeldRequest()
        app.buttons["Start tracking"].click()
        try proxy.release()
        // Hold the start before the server sees it while the competing client starts a timer.
        let start = try proxy.waitForHeldRequest()
        XCTAssertTrue(start.path.contains("/v1/tracking"))
        let timer = try fixture.start(competing)
        try proxy.release()
        dismissTrackingFailure(containing: "changed")
        waitUntil("The reload shows the competing timer") {
            self.taskRow(competing).descendants(matching: .any).matching(identifier: "tracking.active-task").firstMatch.exists
        }
        XCTAssertEqual(try fixture.activeWorklog(), timer)
        let writes = try proxy.requests(method: "PUT", path: "/v1/tracking")
        XCTAssertEqual(writes.count, 1)
        XCTAssertEqual(try XCTUnwrap(writes.first?.status), 409)
    }
}
