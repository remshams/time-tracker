import XCTest

final class WorklogSplitUITests: TrackerUITestCase {
    /// A whole hour at least two hours ago. Worklog times relative to it keep the default split time predictable, and
    /// stepping a quarter past it by a minute doesn't wrap into another hour.
    private let base = TrackerUITestCase.hourStart(hoursAgo: 2)

    func testSplitButtonUsesTheMinuteTypedRightBefore() throws {
        let task = try fixture.create("Typed split")
        let log = try fixture.completed(task, start: base, end: base.addingTimeInterval(1800))
        launch()
        select(task)
        openSplit(log)
        focusMinuteOfFirstPicker()
        app.typeKey("5", modifierFlags: [])
        clickAtOnce(app.buttons["worklog-split.confirm"])
        waitUntil("Split sheet closes") { !self.element("worklog-split.time").exists }
        let (_, later) = try halves(of: log, in: fixture.worklogs(task))
        XCTAssertEqual(TrackerFixture.date(later.start), base.addingTimeInterval(300))
    }

    func testRunningSplitMovesTheLaterHalfAndKeepsTrackingOnTheDestination() throws {
        let source = try fixture.create("Running split source")
        let destination = try fixture.create("Running split destination")
        // Listed before the destination, so it takes the half if the typed name is lost.
        _ = try fixture.create("Running split other")
        let log = try fixture.start(source, at: base.addingTimeInterval(0.375))
        launch()
        select(source)
        openSplit(log)
        element("worklog-split.move").click()
        XCTAssertTrue(element("worklog-split.candidate.\(destination.id)").waitForExistence(timeout: timeout))
        app.typeText("destination")
        // The button is disabled until the search for the whole name has finished.
        waitUntil("The search finishes") {
            self.element("worklog-split.search").value as? String == "destination"
                && self.app.buttons["worklog-split.confirm"].isEnabled
        }
        app.typeKey(.return, modifierFlags: [])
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

    /// The stored halves of a split without a move: the one with the original ID, then the new one.
    private func halves(of log: FixtureWorklog, in worklogs: [FixtureWorklog]) throws
        -> (FixtureWorklog, FixtureWorklog) {
        XCTAssertEqual(worklogs.count, 2)
        let earlier = try XCTUnwrap(worklogs.first { $0.id == log.id })
        let later = try XCTUnwrap(worklogs.first { $0.id != log.id })
        return (earlier, later)
    }
}
