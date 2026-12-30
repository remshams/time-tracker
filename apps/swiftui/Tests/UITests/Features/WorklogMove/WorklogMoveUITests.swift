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

    func testAnotherTaskCanBeTypedAfterARefusedMove() throws {
        let source = try fixture.create("Source")
        let busy = try fixture.create("Busy")
        let vacant = try fixture.create("Vacant")
        let start = Date().addingTimeInterval(-3600)
        let end = start.addingTimeInterval(600)
        _ = try fixture.completed(busy, start: start, end: end)
        let log = try fixture.completed(source, start: start, end: end)
        launch()
        select(source)
        openMove(log)
        app.typeText("busy")
        waitUntil("The search finds only the busy task") {
            self.element("worklog-move.candidate.\(busy.id)").exists
                && !self.element("worklog-move.candidate.\(vacant.id)").exists
        }
        app.typeKey(.return, modifierFlags: [])
        waitForText("worklog-move.error", containing: "overlaps")
        app.typeKey("a", modifierFlags: .command)
        app.typeText("vacant")
        XCTAssertTrue(element("worklog-move.candidate.\(vacant.id)").waitForExistence(timeout: timeout))
        app.typeKey(.return, modifierFlags: [])
        waitUntil("The corrected dialog closes") { !self.element("worklog-move.search").exists }
        XCTAssertEqual(try fixture.worklogs(vacant).map(\.id), [log.id])
    }
}
