import XCTest

final class TaskArchivingUITests: TrackerUITestCase {
    func testArchiveAndImmediateUnarchivePreserveHistoryAndCurrentTab() throws {
        let target = try fixture.create("Archive target")
        let fallback = try fixture.create("Fallback task")
        let log = try fixture.completed(target, start: Date().addingTimeInterval(-3600), end: Date().addingTimeInterval(-1800))
        launch()
        select(target)
        taskRow(target).rightClick()
        app.menuItems["Archive task..."].click()
        XCTAssertTrue(app.buttons["task-archive.cancel"].waitForExistence(timeout: timeout))
        app.buttons["task-archive.cancel"].click()
        waitUntil("Archive confirmation closes") { !self.app.buttons["task-archive.confirm"].exists }
        app.buttons["Archive task"].click()
        XCTAssertTrue(app.buttons["task-archive.confirm"].waitForExistence(timeout: timeout))
        app.buttons["task-archive.confirm"].click()
        waitUntil("Archived task leaves Active") { !self.taskRow(target).exists }
        XCTAssertTrue(taskRow(fallback).exists)
        waitUntil("Details select the remaining active task") {
            self.element("task-details.task.\(fallback.id)").exists
                && self.taskDetailsNameText == fallback.name
        }
        XCTAssertEqual(taskDetailsNameText, fallback.name)
        showTab("Archived")
        select(target)
        XCTAssertTrue(element("worklog-history.row.\(log.id)").waitForExistence(timeout: timeout))
        app.buttons["Unarchive task"].click()
        waitUntil("Restored task leaves Archived") { !self.taskRow(target).exists }
        XCTAssertTrue(element("task-sidebar.empty").exists)
        showTab("Active")
        select(target)
        XCTAssertTrue(element("worklog-history.row.\(log.id)").exists)
        XCTAssertEqual(try fixture.worklogs(target), [log])
        XCTAssertFalse(try XCTUnwrap(fixture.tasks().first { $0.id == target.id }).archived)
        relaunch()
        select(target)
        XCTAssertTrue(element("worklog-history.row.\(log.id)").waitForExistence(timeout: timeout))
    }
}
