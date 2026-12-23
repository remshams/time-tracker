import XCTest

@MainActor
final class BulkTaskArchivingUITests: TrackerUITestCase {
    private var seed: ArchiveSeed!

    override func setUpWithError() throws {
        try super.setUpWithError()
        seed = try fixture.seed()
        launch()
        waitUntil("Archive action becomes available") { self.app.buttons["bulk-archive.open"].isEnabled }
    }

    override func tearDownWithError() throws {
        seed = nil
        try super.tearDownWithError()
    }

    func testDialogFrameStaysStableDuringLoadingRefreshValidationAndCompletion() throws {
        let loadingFrame = try fixture.withLockedDatabase {
            openDialog()
            assertLoading()
            return app.sheets.firstMatch.frame
        }
        assertCandidates([seed.old, seed.medium], count: 2)
        assertDialogFrame(loadingFrame)

        let refreshFrame = try fixture.withLockedDatabase {
            app.buttons["bulk-archive.refresh"].click()
            assertLoading()
            XCTAssertEqual(element("bulk-archive.count").value as? String, "2 tasks to archive")
            XCTAssertTrue(element("bulk-archive.candidate.\(seed.old.id)").exists)
            XCTAssertTrue(element("bulk-archive.candidate.\(seed.medium.id)").exists)
            XCTAssertFalse(confirm.isEnabled)
            return app.sheets.firstMatch.frame
        }
        assertFrame(refreshFrame, equals: loadingFrame)
        assertCandidates([seed.old, seed.medium], count: 2)
        assertDialogFrame(loadingFrame)

        replaceDays("0")
        XCTAssertTrue(element("bulk-archive.error").waitForExistence(timeout: timeout))
        assertDialogFrame(loadingFrame)
        replaceDays("45")
        XCTAssertTrue(element("bulk-archive.empty").waitForExistence(timeout: timeout))
        assertDialogFrame(loadingFrame)
        replaceDays("14")
        assertCandidates([seed.old, seed.medium], count: 2)
        assertDialogFrame(loadingFrame)
        replaceDays("30")
        assertCandidates([seed.old], count: 1)
        assertDialogFrame(loadingFrame)
        confirm.click()
        assertResult("Archived 1 task.")
        assertDialogFrame(loadingFrame)
        cancelDialog()
        try assertArchived([seed.old])
        try assertRunningTimer()
    }

    func testConfirmArchivesPreviewAndPreservesRunningTimerAcrossRelaunch() throws {
        openDialog()
        assertCandidates([seed.old, seed.medium], count: 2)
        confirm.click()
        assertResult("Archived 2 tasks.")
        cancelDialog()
        try assertArchived([seed.old, seed.medium])
        try assertRunningTimer()
        assertSidebar([seed.recent, seed.running], excluded: [seed.old, seed.medium])
        showTab("Archived")
        assertSidebar([seed.old, seed.medium], excluded: [seed.recent, seed.running])

        app.terminate()
        launch()
        showTab("Archived")
        assertSidebar([seed.old, seed.medium], excluded: [seed.recent, seed.running])
        showTab("Active")
        assertSidebar([seed.recent, seed.running], excluded: [seed.old, seed.medium])
        try assertRunningTimer()
        try assertArchived([seed.old, seed.medium])
    }

    func testDelayedRefreshShowsProgressWithoutMovingTheDialogAndCancelsOnDismissal() throws {
        openDialog()
        assertCandidates([seed.old, seed.medium], count: 2)
        let frame = app.sheets.firstMatch.frame
        let progress = app.activityIndicators["bulk-archive.refresh"]
        XCTAssertFalse(progress.exists)
        try fixture.withLockedDatabase {
            app.buttons["bulk-archive.refresh"].click()
            assertLoading()
            XCTAssertFalse(confirm.isEnabled)
            XCTAssertTrue(progress.waitForExistence(timeout: timeout))
            XCTAssertTrue(element("bulk-archive.candidate.\(seed.old.id)").exists)
            assertDialogFrame(frame)
            cancelDialog()
        }
        openDialog()
        assertCandidates([seed.old, seed.medium], count: 2)
        waitUntil("Refresh completes with no stale progress indicator") {
            self.app.buttons["bulk-archive.refresh"].isEnabled && !progress.exists
        }
        assertDialogFrame(frame)
        cancelDialog()
    }

    private var days: XCUIElement { app.textFields["bulk-archive.days"] }
    private var confirm: XCUIElement { app.buttons["bulk-archive.confirm"] }

    private func openDialog() {
        app.buttons["bulk-archive.open"].click()
        XCTAssertTrue(days.waitForExistence(timeout: timeout))
    }

    private func replaceDays(_ text: String) {
        days.click()
        days.typeKey("a", modifierFlags: .command)
        days.typeText(text)
    }

    private func assertLoading() {
        let refresh = element("bulk-archive.refresh")
        let expectation = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            refresh.exists && refresh.label == "Refreshing preview" && !refresh.isEnabled
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [expectation], timeout: 3), .completed,
                       "The refresh icon must indicate loading while the database is locked.")
    }

    private func assertDialogFrame(_ expected: CGRect, file: StaticString = #filePath, line: UInt = #line) {
        assertFrame(app.sheets.firstMatch.frame, equals: expected, file: file, line: line)
    }

    private func assertFrame(_ actual: CGRect, equals expected: CGRect, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertGreaterThan(expected.width, 0, file: file, line: line)
        XCTAssertGreaterThan(expected.height, 0, file: file, line: line)
        XCTAssertEqual(actual.width, expected.width, accuracy: 1, "Dialog width changed.", file: file, line: line)
        XCTAssertEqual(actual.height, expected.height, accuracy: 1, "Dialog height changed.", file: file, line: line)
        XCTAssertEqual(actual.minX, expected.minX, accuracy: 1, "Dialog moved horizontally.", file: file, line: line)
        XCTAssertEqual(actual.minY, expected.minY, accuracy: 1, "Dialog moved vertically.", file: file, line: line)
    }

    private func assertCandidates(_ expected: [FixtureTask], count: Int, file: StaticString = #filePath, line: UInt = #line) {
        let text = "\(count) \(count == 1 ? "task" : "tasks") to archive"
        waitUntil("Preview displays \(text)", file: file, line: line) {
            let value = self.element("bulk-archive.count")
            return value.exists && value.value as? String == text && expected.allSatisfy {
                self.element("bulk-archive.candidate.\($0.id)").exists
            }
        }
        let expectedIDs = Set(expected.map(\.id))
        for task in [seed.old, seed.medium, seed.recent, seed.running] where !expectedIDs.contains(task.id) {
            XCTAssertFalse(element("bulk-archive.candidate.\(task.id)").exists, "Unexpected candidate \(task.name).", file: file, line: line)
        }
    }

    private func assertResult(_ text: String) {
        waitUntil("Archive reports its actual count") {
            let result = self.element("bulk-archive.result")
            guard result.exists else { return false }
            return result.value as? String == text
                || result.staticTexts.matching(NSPredicate(format: "value == %@", text)).firstMatch.exists
        }
    }

    private func cancelDialog() {
        app.buttons["bulk-archive.cancel"].click()
        waitUntil("Archive dialog closes") { !self.days.exists }
    }

    private func assertSidebar(_ expected: [FixtureTask], excluded: [FixtureTask]) {
        waitUntil("Sidebar displays the selected task state") {
            expected.allSatisfy { self.element("task-sidebar.task.\($0.id)").exists }
                && excluded.allSatisfy { !self.element("task-sidebar.task.\($0.id)").exists }
        }
    }

    private func assertArchived(_ expected: [FixtureTask], file: StaticString = #filePath, line: UInt = #line) throws {
        let tasks = try fixture.tasks()
        XCTAssertEqual(Set(tasks.map(\.id)), Set([seed.old, seed.medium, seed.recent, seed.running].map(\.id)), file: file, line: line)
        XCTAssertEqual(Set(tasks.filter(\.archived).map(\.id)), Set(expected.map(\.id)), file: file, line: line)
    }

    private func assertRunningTimer() throws {
        XCTAssertEqual(try fixture.activeWorklog(), seed.worklog, "Archiving must preserve the running worklog's identity and start.")
        let indicator = element("tracking.active-task")
        XCTAssertTrue(indicator.waitForExistence(timeout: timeout))
        XCTAssertEqual(indicator.label, "Tracking")
        element("task-sidebar.task.\(seed.running.id)").click()
        XCTAssertTrue(app.buttons["Stop tracking"].waitForExistence(timeout: timeout))
    }

}
