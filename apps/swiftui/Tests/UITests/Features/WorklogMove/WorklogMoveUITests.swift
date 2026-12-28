import XCTest

final class WorklogMoveUITests: TrackerUITestCase {
    func testCompletedMoveFromArchivedHistoryPreservesIdentityTimesAndSelection() throws {
        let source = try fixture.create("Source archive")
        let destination = try fixture.create("Destination development")
        let log = try fixture.completed(source, start: Date().addingTimeInterval(-3600.375), end: Date().addingTimeInterval(-1800.625))
        try fixture.archive(source)
        launch()
        showTab("Archived")
        select(source)
        openMove(log)
        replaceText(app.textFields["worklog-move.search"], "dstdvl")
        XCTAssertTrue(element("worklog-move.candidate.\(destination.id)").waitForExistence(timeout: timeout))
        app.typeKey(.return, modifierFlags: [])
        waitUntil("Move sheet closes") { !self.element("worklog-move.search").exists }
        XCTAssertTrue(element("task-details.task.\(source.id)").exists)
        XCTAssertEqual(taskDetailsNameText, source.name)
        XCTAssertTrue(element("worklog-history.empty").waitForExistence(timeout: timeout))
        XCTAssertTrue(try fixture.worklogs(source).isEmpty)
        let moved = try XCTUnwrap(fixture.worklogs(destination).first)
        XCTAssertEqual(moved.id, log.id)
        XCTAssertEqual(moved.start, log.start)
        XCTAssertEqual(moved.end, log.end)
        XCTAssertEqual(moved.taskID, destination.id)
        relaunch()
        showTab("Active")
        select(destination)
        XCTAssertTrue(element("worklog-history.row.\(log.id)").waitForExistence(timeout: timeout))
    }
}
