import XCTest

class WorklogSplitUITests: TrackerUITestCase {
    /// A whole hour at least two hours ago. Worklog times relative to it keep the default split time predictable, and
    /// stepping a quarter past it by a minute doesn't wrap into another hour.
    private let base = Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970 / 3600) * 3600 - 7200)

    func testCompletedSplitStoresTwoAdjacentWorklogsAtTheMidpoint() throws {
        let task = try fixture.create("Completed split")
        let log = try fixture.completed(task, start: base.addingTimeInterval(12.375),
                                        end: base.addingTimeInterval(1812.625))
        launch()
        select(task)
        openSplit(log)
        // The midpoint, 15:12.5 after the base minute, rounds to 15:00.
        XCTAssertTrue(previewLabel("earlier").hasSuffix("\(task.name), 14 minutes"))
        XCTAssertTrue(previewLabel("later").hasSuffix("\(task.name), 15 minutes"))
        app.buttons["worklog-split.confirm"].click()
        waitUntil("Split sheet closes") { !self.element("worklog-split.time").exists }
        let (earlier, later) = try halves(of: log, in: fixture.worklogs(task))
        XCTAssertEqual(earlier.start, log.start)
        XCTAssertEqual(earlier.end, later.start)
        XCTAssertEqual(later.end, log.end)
        XCTAssertEqual(try parsed(later.start), base.addingTimeInterval(900))
        XCTAssertEqual(later.taskID, task.id)
        relaunch()
        select(task)
        XCTAssertTrue(element("worklog-history.row.\(earlier.id)").waitForExistence(timeout: timeout))
        XCTAssertTrue(element("worklog-history.row.\(later.id)").exists)
    }

    func testSteppedSplitTimeUpdatesThePreviewAndIsStored() throws {
        let task = try fixture.create("Stepped split")
        let log = try fixture.completed(task, start: base, end: base.addingTimeInterval(1800))
        launch()
        select(task)
        openSplit(log)
        let original = previewLabel("earlier")
        stepMinute("worklog-split.time")
        waitUntil("The preview follows the split time") { self.previewLabel("earlier") != original }
        app.buttons["worklog-split.confirm"].click()
        waitUntil("Split sheet closes") { !self.element("worklog-split.time").exists }
        let (_, later) = try halves(of: log, in: fixture.worklogs(task))
        XCTAssertEqual(try parsed(later.start), base.addingTimeInterval(960))
    }

    func testRunningSplitMovesTheLaterHalfAndKeepsTrackingOnTheDestination() throws {
        let source = try fixture.create("Running split source")
        let destination = try fixture.create("Running split destination")
        let log = try fixture.start(source, at: base.addingTimeInterval(0.375))
        launch()
        select(source)
        openSplit(log)
        chooseDestination(destination)
        app.buttons["worklog-split.confirm"].click()
        waitUntil("Running split closes") { !self.element("worklog-split.time").exists }
        let running = try XCTUnwrap(fixture.activeWorklog())
        XCTAssertNotEqual(running.id, log.id)
        XCTAssertEqual(running.taskID, destination.id)
        XCTAssertNil(running.end)
        let earlier = try XCTUnwrap(fixture.worklogs(source).first)
        XCTAssertEqual(earlier.id, log.id)
        XCTAssertEqual(earlier.start, log.start)
        XCTAssertEqual(earlier.end, running.start)
        select(destination)
        XCTAssertTrue(app.buttons["Stop tracking"].waitForExistence(timeout: timeout))
        relaunch()
        XCTAssertEqual(try fixture.activeWorklog(), running)
    }

    func testMovedEarlierHalfKeepsTheOriginalIdentityOnTheDestination() throws {
        let source = try fixture.create("Earlier split source")
        let destination = try fixture.create("Earlier split destination")
        let log = try fixture.completed(source, start: base, end: base.addingTimeInterval(1800))
        launch()
        select(source)
        openSplit(log)
        chooseDestination(destination)
        app.radioButtons["Earlier"].click()
        app.buttons["worklog-split.confirm"].click()
        waitUntil("Split sheet closes") { !self.element("worklog-split.time").exists }
        let moved = try XCTUnwrap(fixture.worklogs(destination).first)
        let kept = try XCTUnwrap(fixture.worklogs(source).first)
        XCTAssertEqual(moved.id, log.id)
        XCTAssertEqual(moved.start, log.start)
        XCTAssertEqual(moved.end, kept.start)
        XCTAssertNotEqual(kept.id, log.id)
        XCTAssertEqual(kept.end, log.end)
        XCTAssertTrue(element("task-details.task.\(source.id)").exists)
    }

    func testShortWorklogExplainsWhySplitIsDisabledAndEscapeLeavesItUnchanged() throws {
        let task = try fixture.create("Short split")
        let log = try fixture.completed(task, start: base.addingTimeInterval(10), end: base.addingTimeInterval(40))
        launch()
        select(task)
        openSplit(log)
        waitForText("worklog-split.validation", containing: "no whole minute")
        XCTAssertFalse(app.buttons["worklog-split.confirm"].isEnabled)
        XCTAssertFalse(element("worklog-split.preview.earlier").exists)
        app.typeKey(.escape, modifierFlags: [])
        waitUntil("Escape cancels the split") { !self.element("worklog-split.time").exists }
        XCTAssertEqual(try fixture.worklogs(task), [log])
    }

    func testDestinationSearchExcludesSourceAndArchivedTasksAndBlocksAnEmptyResult() throws {
        let source = try fixture.create("Search split source")
        let destination = try fixture.create("Destination alpha")
        let archived = try fixture.create("Destination archived")
        _ = try fixture.archive(archived)
        let log = try fixture.completed(source, start: base, end: base.addingTimeInterval(1800))
        launch()
        select(source)
        openSplit(log)
        XCTAssertFalse(element("worklog-split.search").exists)
        element("worklog-split.move").click()
        XCTAssertTrue(element("worklog-split.candidate.\(destination.id)").waitForExistence(timeout: timeout))
        XCTAssertFalse(element("worklog-split.candidate.\(source.id)").exists)
        XCTAssertFalse(element("worklog-split.candidate.\(archived.id)").exists)
        replaceText(app.textFields["worklog-split.search"], "No matching destination")
        XCTAssertTrue(element("worklog-split.empty").waitForExistence(timeout: timeout))
        XCTAssertFalse(app.buttons["worklog-split.confirm"].isEnabled)
        element("worklog-split.move").click()
        waitUntil("A split without a move is possible again") { self.app.buttons["worklog-split.confirm"].isEnabled }
        app.buttons["worklog-split.cancel"].click()
        waitUntil("Cancel closes the split") { !self.element("worklog-split.time").exists }
        XCTAssertEqual(try fixture.worklogs(source), [log])
    }

    func testOverlappingDestinationRejectsSplitWithoutChangingEitherWorklog() throws {
        let source = try fixture.create("Overlap split source")
        let destination = try fixture.create("Overlap split destination")
        let log = try fixture.completed(source, start: base, end: base.addingTimeInterval(1800))
        let existing = try fixture.completed(destination, start: base.addingTimeInterval(1200),
                                             end: base.addingTimeInterval(1500))
        launch()
        select(source)
        openSplit(log)
        chooseDestination(destination)
        app.buttons["worklog-split.confirm"].click()
        XCTAssertTrue(element("worklog-split.error").waitForExistence(timeout: timeout))
        XCTAssertEqual(try fixture.worklogs(source), [log])
        XCTAssertEqual(try fixture.worklogs(destination), [existing])
        app.buttons["worklog-split.cancel"].click()
    }

    func testExternallyCorrectedWorklogShowsConflictOnConfirmAndReopenedSplitSucceeds() throws {
        let task = try fixture.create("Conflict split")
        let end = base.addingTimeInterval(1800)
        let log = try fixture.completed(task, start: base, end: end)
        launch()
        select(task)
        openSplit(log)
        let external = try fixture.correct(log, start: base.addingTimeInterval(60), end: end)
        app.buttons["worklog-split.confirm"].click()
        waitForText("worklog-split.error", containing: "changed")
        XCTAssertEqual(try fixture.worklogs(task), [external])
        app.buttons["worklog-split.cancel"].click()
        waitUntil("Split closes") { !self.element("worklog-split.time").exists }
        waitForHistoryDuration(of: external)
        openSplit(external)
        app.buttons["worklog-split.confirm"].click()
        waitUntil("Reopened split closes") { !self.element("worklog-split.time").exists }
        XCTAssertEqual(try fixture.worklogs(task).count, 2)
    }

    private func previewLabel(_ half: String) -> String {
        let preview = element("worklog-split.preview.\(half)")
        XCTAssertTrue(preview.waitForExistence(timeout: timeout))
        return preview.label
    }

    private func chooseDestination(_ task: FixtureTask) {
        element("worklog-split.move").click()
        let candidate = element("worklog-split.candidate.\(task.id)")
        XCTAssertTrue(candidate.waitForExistence(timeout: timeout))
        candidate.click()
    }

    /// The stored halves of a split without a move: the one with the original ID, then the new one.
    private func halves(of log: FixtureWorklog, in worklogs: [FixtureWorklog]) throws
        -> (FixtureWorklog, FixtureWorklog) {
        XCTAssertEqual(worklogs.count, 2)
        let earlier = try XCTUnwrap(worklogs.first { $0.id == log.id })
        let later = try XCTUnwrap(worklogs.first { $0.id != log.id })
        return (earlier, later)
    }

    private func parsed(_ timestamp: String) throws -> Date {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return try XCTUnwrap(formatter.date(from: timestamp) ?? ISO8601DateFormatter().date(from: timestamp))
    }
}

final class ServerWorklogSplitUITests: WorklogSplitUITests {
    override var fixtureSource: TrackerFixture.Source { .server }
}
