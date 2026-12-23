import XCTest

@MainActor
private extension TrackerUITestCase {
    func openBulkPreview() {
        let open = app.buttons["bulk-archive.open"]
        waitUntil("Bulk archive becomes available") { open.exists && open.isEnabled }
        open.click()
        XCTAssertTrue(element("bulk-archive.days").waitForExistence(timeout: timeout))
    }
}

final class BulkTaskArchivingExtendedUITests: TrackerUITestCase {
    func testChangedCandidatesRejectConfirmationAndRequireFreshPreview() throws {
        let old = try fixture.create("Reviewed inactive task", at: Date().addingTimeInterval(-40 * 86400))
        launch()
        openBulkPreview()
        XCTAssertTrue(element("bulk-archive.candidate.\(old.id)").waitForExistence(timeout: timeout))
        let added = try fixture.create("New inactive candidate", at: Date().addingTimeInterval(-45 * 86400))
        app.buttons["bulk-archive.confirm"].click()
        XCTAssertTrue(element("bulk-archive.error").waitForExistence(timeout: timeout))
        XCTAssertTrue(try fixture.tasks().allSatisfy { !$0.archived })
        XCTAssertFalse(app.buttons["bulk-archive.confirm"].isEnabled)
        app.buttons["bulk-archive.refresh"].click()
        XCTAssertTrue(element("bulk-archive.candidate.\(added.id)").waitForExistence(timeout: timeout))
        waitUntil("Fresh preview permits confirmation") { self.app.buttons["bulk-archive.confirm"].isEnabled }
        app.buttons["bulk-archive.confirm"].click()
        XCTAssertTrue(element("bulk-archive.result").waitForExistence(timeout: timeout))
        XCTAssertEqual(Set(try fixture.tasks().filter(\.archived).map(\.id)), Set([old.id, added.id]))
    }
}

final class ServerBulkTaskArchivingUITests: TrackerUITestCase {
    override var fixtureSource: TrackerFixture.Source { .server }

    // The server archives the tasks that match the preview's period when the command runs,
    // so a candidate added after the preview is archived too.
    func testServerConfirmationArchivesCandidatesThatMatchWhenItRuns() throws {
        let old = try fixture.create("Reviewed inactive task", at: Date().addingTimeInterval(-40 * 86400))
        launch()
        openBulkPreview()
        XCTAssertTrue(element("bulk-archive.candidate.\(old.id)").waitForExistence(timeout: timeout))
        let added = try fixture.create("New inactive candidate", at: Date().addingTimeInterval(-45 * 86400))
        app.buttons["bulk-archive.confirm"].click()
        waitUntil("Archive reports the tasks that matched when it ran") {
            let result = self.element("bulk-archive.result")
            let text = "Archived 2 tasks."
            guard result.exists else { return false }
            return result.value as? String == text
                || result.staticTexts.matching(NSPredicate(format: "value == %@", text)).firstMatch.exists
        }
        XCTAssertFalse(element("bulk-archive.error").exists)
        XCTAssertEqual(Set(try fixture.tasks().filter(\.archived).map(\.id)), Set([old.id, added.id]))
    }

    func testUnconfirmedBulkArchiveReportsFailureAndReloadsTaskListWithoutResubmission() throws {
        let old = try fixture.create("Committed bulk archive", at: Date().addingTimeInterval(-40 * 86400))
        let running = try fixture.create("Protected running task")
        let timer = try fixture.start(running)
        let proxy = try fixture.enableProxy()
        launch()
        openBulkPreview()
        XCTAssertTrue(element("bulk-archive.candidate.\(old.id)").waitForExistence(timeout: timeout))
        try proxy.dropWriteResponses(method: "POST", path: "/v1/tasks/archive-inactive")
        let baseline = try proxy.requests().count
        app.buttons["bulk-archive.confirm"].click()
        waitForText("bulk-archive.error", containing: unconfirmedChangeMessage)
        XCTAssertFalse(app.buttons["bulk-archive.confirm"].isEnabled)
        waitUntil("The reload removes the archived task from Active") { !self.taskRow(old).exists }
        XCTAssertTrue(try XCTUnwrap(fixture.tasks().first { $0.id == old.id }).archived)
        XCTAssertEqual(try fixture.activeWorklog(), timer)
        try assertAcceptedWriteIntent(proxy, method: "POST", path: "/v1/tasks/archive-inactive")
        try assertWriteSentWithoutPriorRead(proxy, after: baseline, method: "POST", path: "/v1/tasks/archive-inactive")
        app.buttons["bulk-archive.refresh"].click()
        XCTAssertTrue(element("bulk-archive.empty").waitForExistence(timeout: timeout))
        try assertAcceptedWriteIntent(proxy, method: "POST", path: "/v1/tasks/archive-inactive")
    }
}
