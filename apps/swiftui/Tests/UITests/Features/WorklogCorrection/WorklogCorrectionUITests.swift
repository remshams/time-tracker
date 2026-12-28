import AppKit
import CoreFoundation
import XCTest

final class WorklogCorrectionUITests: TrackerUITestCase {
    func testCompletedStartCorrectionUsesMinutePrecisionAndPreservesEndFractions() throws {
        let task = try fixture.create("Completed correction")
        // Keep the edit visible in the second-precision duration preview.
        let now = Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970 / 60) * 60 + 30)
        let log = try fixture.completed(task, start: now.addingTimeInterval(-3600.375), end: now.addingTimeInterval(-1800.625))
        launch()
        select(task)
        openCorrection(log)
        let originalPreview = try XCTUnwrap(element("worklog-correction.duration").value as? String)
        stepMinute("worklog-correction.start")
        waitUntil("Corrected start updates the duration preview") {
            guard let preview = self.element("worklog-correction.duration").value as? String else { return false }
            return preview != originalPreview
        }
        app.buttons["worklog-correction.save"].click()
        waitUntil("Completed correction closes") { !self.element("worklog-correction.start").exists }
        let saved = try XCTUnwrap(fixture.worklogs(task).first)
        XCTAssertEqual(saved.id, log.id)
        XCTAssertEqual(saved.taskID, log.taskID)
        XCTAssertNotEqual(saved.start, log.start)
        XCTAssertEqual(saved.end, log.end)
        assertMinutePrecision(saved.start)
        let originalDate = try XCTUnwrap(TrackerFixture.date(log.start))
        XCTAssertEqual(try XCTUnwrap(TrackerFixture.date(saved.start)).timeIntervalSince1970,
                       floor(originalDate.timeIntervalSince1970 / 60) * 60 + 60, accuracy: 0.001)
        relaunch()
        select(task)
        XCTAssertTrue(element("worklog-history.row.\(saved.id)").waitForExistence(timeout: timeout))
        XCTAssertEqual(try fixture.worklogs(task), [saved])
    }

    func testCompletedEndCorrectionPreservesUntouchedStart() throws {
        let task = try fixture.create("End correction")
        let log = try fixture.completed(task, start: Date().addingTimeInterval(-3600.375), end: Date().addingTimeInterval(-1800.625))
        try enableButtonKeyboardNavigation()
        launch()
        select(task)
        openCorrection(log)
        stepMinute("worklog-correction.end", direction: .downArrow)
        let save = app.buttons["worklog-correction.save"]
        for _ in 0..<16 {
            if hasKeyboardFocus(save) { break }
            app.typeKey(.tab, modifierFlags: [])
        }
        XCTAssertTrue(hasKeyboardFocus(save), "Tab reaches the Save button.")
        XCTAssertTrue(save.isEnabled)
        app.typeKey(.return, modifierFlags: [])
        waitUntil("Return saves corrected end") { !self.element("worklog-correction.start").exists }
        let saved = try XCTUnwrap(fixture.worklogs(task).first)
        XCTAssertEqual(saved.id, log.id)
        XCTAssertEqual(saved.start, log.start)
        XCTAssertNotEqual(saved.end, log.end)
        let savedEnd = try XCTUnwrap(saved.end)
        assertMinutePrecision(savedEnd)
        let originalEnd = try XCTUnwrap(TrackerFixture.date(try XCTUnwrap(log.end)))
        XCTAssertEqual(try XCTUnwrap(TrackerFixture.date(savedEnd)).timeIntervalSince1970,
                       floor(originalEnd.timeIntervalSince1970 / 60) * 60 - 60, accuracy: 0.001)
    }

    func testReturnAndTheSaveButtonSaveTheMinuteTypedRightBefore() throws {
        let task = try fixture.create("Typed correction")
        let hour = Self.hourStart(hoursAgo: 2)
        let log = try fixture.completed(task, start: hour.addingTimeInterval(600), end: hour.addingTimeInterval(1800))
        launch()
        select(task)
        openCorrection(log)
        focusMinuteOfFirstPicker()
        app.typeKey("5", modifierFlags: [])
        app.typeKey(.return, modifierFlags: [])
        waitUntil("One Return saves the typed minute") { !self.element("worklog-correction.start").exists }
        let returned = try XCTUnwrap(fixture.worklogs(task).first)
        XCTAssertEqual(TrackerFixture.date(returned.start), hour.addingTimeInterval(300))
        XCTAssertEqual(returned.end, log.end)

        openCorrection(returned)
        focusMinuteOfFirstPicker()
        app.typeKey("3", modifierFlags: [])
        clickAtOnce(app.buttons["worklog-correction.save"])
        waitUntil("One click saves the typed minute") { !self.element("worklog-correction.start").exists }
        let clicked = try XCTUnwrap(fixture.worklogs(task).first)
        XCTAssertEqual(TrackerFixture.date(clicked.start), hour.addingTimeInterval(180))
    }

    func testThePreviewFollowsADeletedDigitAndALaterDigitContinuesTheNumber() throws {
        let task = try fixture.create("Deleted digit")
        let hour = Self.hourStart(hoursAgo: 2)
        let log = try fixture.completed(task, start: hour.addingTimeInterval(600), end: hour.addingTimeInterval(1800))
        launch()
        select(task)
        openCorrection(log)
        focusMinuteOfFirstPicker()
        app.typeKey(.delete, modifierFlags: [])
        waitUntil("The preview starts at minute 1") {
            self.element("worklog-correction.duration").value as? String == "0:29:00"
        }
        app.typeKey("5", modifierFlags: [])
        waitUntil("The preview starts at minute 15") {
            self.element("worklog-correction.duration").value as? String == "0:15:00"
        }
        app.buttons["worklog-correction.save"].click()
        waitUntil("Correction closes") { !self.element("worklog-correction.start").exists }
        let saved = try XCTUnwrap(fixture.worklogs(task).first)
        XCTAssertEqual(TrackerFixture.date(saved.start), hour.addingTimeInterval(900))
    }

    func testRunningStartCorrectionKeepsExactTimerIdentityAndTracking() throws {
        let task = try fixture.create("Running correction")
        let log = try fixture.start(task, at: Date().addingTimeInterval(-3600.375))
        launch()
        select(task)
        openCorrection(log)
        XCTAssertFalse(element("worklog-correction.end").exists)
        stepMinute("worklog-correction.start")
        app.buttons["worklog-correction.save"].click()
        waitUntil("Running correction closes") { !self.element("worklog-correction.start").exists }
        let saved = try XCTUnwrap(fixture.activeWorklog())
        XCTAssertEqual(saved.id, log.id)
        XCTAssertEqual(saved.taskID, log.taskID)
        XCTAssertNil(saved.end)
        XCTAssertNotEqual(saved.start, log.start)
        XCTAssertTrue(app.buttons["Stop tracking"].isEnabled)
        XCTAssertTrue(element("tracking.active-task").exists)
    }

    private func assertMinutePrecision(_ timestamp: String, file: StaticString = #filePath, line: UInt = #line) {
        guard let date = TrackerFixture.date(timestamp) else { XCTFail("Invalid saved timestamp \(timestamp)", file: file, line: line); return }
        XCTAssertEqual(date.timeIntervalSince1970.truncatingRemainder(dividingBy: 60), 0,
                       accuracy: 0.001, file: file, line: line)
    }
}
