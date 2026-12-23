import XCTest

final class WorklogDeletionUITests: TrackerUITestCase {
    private func openDeletion(_ log: FixtureWorklog) {
        openWorklogAction(log, title: "Delete...", sheetID: "worklog-deletion.summary")
    }

    func testConfirmedDeletionRemovesOnlyTheSelectedWorklogPermanently() throws {
        let task = try fixture.create("Deletion task")
        let kept = try fixture.completed(task, start: Date().addingTimeInterval(-7200), end: Date().addingTimeInterval(-5400))
        let log = try fixture.completed(task, start: Date().addingTimeInterval(-3600.375), end: Date().addingTimeInterval(-1800.625))
        launch()
        select(task)
        openDeletion(log)
        app.buttons["worklog-deletion.confirm"].click()
        waitUntil("Deletion sheet closes") { !self.element("worklog-deletion.summary").exists }
        waitUntil("Deleted row disappears") { !self.element("worklog-history.row.\(log.id)").exists }
        XCTAssertTrue(element("worklog-history.row.\(kept.id)").exists)
        XCTAssertEqual(try fixture.worklogs(task), [kept])
        relaunch()
        select(task)
        XCTAssertTrue(element("worklog-history.row.\(kept.id)").waitForExistence(timeout: timeout))
        XCTAssertFalse(element("worklog-history.row.\(log.id)").exists)
    }
}
