import XCTest

/// One journey against a real server. The other local tests don't repeat there, because the Rust bridge tests run every
/// task and worklog write against a server.
final class ServerJourneyUITests: TrackerUITestCase {
    override var fixtureSource: TrackerFixture.Source { .server }

    func testTaskIsCreatedTrackedAndItsWorklogEditedSplitAndDeletedOnTheServer() throws {
        launch()
        openCreation()
        app.textFields["task-name.input"].typeText("Server journey")
        app.typeKey(.return, modifierFlags: [])
        waitUntil("Creation sheet closes") { !self.element("task-name.input").exists }
        let task = try XCTUnwrap(fixture.tasks().first)
        XCTAssertEqual(task.name, "Server journey")

        // A tracked worklog is only seconds long. This older one has room for an edit and a split, and its minute
        // can step back without wrapping into another hour. It is seeded first, because a worklog can't start before
        // one that exists.
        let base = Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970 / 3600) * 3600 - 7200)
        let log = try fixture.completed(task, start: base.addingTimeInterval(900), end: base.addingTimeInterval(1800))
        relaunch()

        select(task)
        app.buttons["Start tracking"].click()
        assertRunning(task)
        let running = try XCTUnwrap(fixture.activeWorklog())
        let stop = app.buttons["Stop tracking"]
        waitUntil("The app has applied the start result") { stop.exists && stop.isEnabled }
        stop.click()
        assertStopped()
        // The reload moves the older row down, so the menu must not open before it has arrived.
        let trackedSummary = element("worklog-history.summary.\(running.id)")
        waitUntil("The history shows the stopped worklog") {
            trackedSummary.exists && !trackedSummary.label.hasSuffix(", running")
        }
        let tracked = try XCTUnwrap(fixture.worklogs(task).first { $0.id == running.id })
        XCTAssertEqual(tracked.start, running.start)
        XCTAssertNotNil(tracked.end)

        openCorrection(log)
        stepMinute("worklog-correction.start", direction: .downArrow)
        app.buttons["worklog-correction.save"].click()
        waitUntil("Correction closes") { !self.element("worklog-correction.start").exists }
        let corrected = try XCTUnwrap(fixture.worklogs(task).first { $0.id == log.id })
        XCTAssertEqual(try date(corrected.start), base.addingTimeInterval(840))
        XCTAssertEqual(corrected.end, log.end)
        // The sheet closes before the history reloads, and Split opens with the times of the row.
        waitUntil("The row shows the corrected duration") {
            self.element("worklog-history.summary.\(log.id)").label.hasSuffix(", 16 minutes")
        }

        openSplit(corrected)
        app.buttons["worklog-split.confirm"].click()
        waitUntil("Split sheet closes") { !self.element("worklog-split.time").exists }
        let halves = try fixture.worklogs(task).filter { $0.id != tracked.id }
        XCTAssertEqual(halves.count, 2)
        let earlier = try XCTUnwrap(halves.first { $0.id == log.id })
        let later = try XCTUnwrap(halves.first { $0.id != log.id })
        XCTAssertEqual(earlier.start, corrected.start)
        XCTAssertEqual(earlier.end, later.start)
        XCTAssertEqual(later.end, log.end)

        openWorklogAction(later, title: "Delete...", sheetID: "worklog-deletion.summary")
        app.buttons["worklog-deletion.confirm"].click()
        waitUntil("Deletion sheet closes") { !self.element("worklog-deletion.summary").exists }
        waitUntil("The deleted row disappears") { !self.element("worklog-history.row.\(later.id)").exists }
        XCTAssertEqual(Set(try fixture.worklogs(task).map(\.id)), [tracked.id, earlier.id])
    }

    private func date(_ timestamp: String) throws -> Date {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return try XCTUnwrap(formatter.date(from: timestamp) ?? ISO8601DateFormatter().date(from: timestamp))
    }
}
