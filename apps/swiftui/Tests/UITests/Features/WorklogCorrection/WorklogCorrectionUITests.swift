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
        let originalDate = try parsed(log.start)
        XCTAssertEqual(try parsed(saved.start).timeIntervalSince1970,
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
            if save.debugDescription.contains("Keyboard Focused") { break }
            app.typeKey(.tab, modifierFlags: [])
        }
        XCTAssertTrue(save.debugDescription.contains("Keyboard Focused"), "Tab reaches the Save button.")
        XCTAssertTrue(save.isEnabled)
        app.typeKey(.return, modifierFlags: [])
        waitUntil("Return saves corrected end") { !self.element("worklog-correction.start").exists }
        let saved = try XCTUnwrap(fixture.worklogs(task).first)
        XCTAssertEqual(saved.id, log.id)
        XCTAssertEqual(saved.start, log.start)
        XCTAssertNotEqual(saved.end, log.end)
        let savedEnd = try XCTUnwrap(saved.end)
        assertMinutePrecision(savedEnd)
        let originalEnd = try parsed(try XCTUnwrap(log.end))
        XCTAssertEqual(try parsed(savedEnd).timeIntervalSince1970,
                       floor(originalEnd.timeIntervalSince1970 / 60) * 60 - 60, accuracy: 0.001)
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

    private func parsed(_ timestamp: String) throws -> Date {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return try XCTUnwrap(formatter.date(from: timestamp) ?? ISO8601DateFormatter().date(from: timestamp))
    }

    private func enableButtonKeyboardNavigation() throws {
        let key = "AppleKeyboardUIMode" as CFString
        let applicationID = kCFPreferencesAnyApplication
        let user = kCFPreferencesCurrentUser
        let host = kCFPreferencesAnyHost
        XCTAssertTrue(CFPreferencesSynchronize(applicationID, user, host))
        let previous = CFPreferencesCopyValue(key, applicationID, user, host)
        let directory = fixture.directory
        let previousKeyboardAccess = try Self.keyboardAccessInFreshProcess(directory: directory)
        let notify: @MainActor () -> Void = {
            DistributedNotificationCenter.default().postNotificationName(
                Notification.Name("com.apple.KeyboardUIModeDidChange"), object: nil,
                userInfo: nil, deliverImmediately: true
            )
        }
        let restore: @MainActor () throws -> Void = {
            CFPreferencesSetValue(key, previous, applicationID, user, host)
            XCTAssertTrue(CFPreferencesSynchronize(applicationID, user, host),
                          "Restore the original system keyboard-navigation preference.")
            notify()
            let restored = CFPreferencesCopyValue(key, applicationID, user, host)
            if let previous {
                XCTAssertNotNil(restored)
                if let restored { XCTAssertTrue(CFEqual(previous, restored)) }
            } else {
                XCTAssertNil(restored)
            }
            XCTAssertEqual(try Self.keyboardAccessInFreshProcess(directory: directory), previousKeyboardAccess,
                           "A fresh AppKit process reads the original keyboard-navigation mode.")
        }
        addTeardownBlock { try await restore() }
        CFPreferencesSetValue(key, NSNumber(value: 3), applicationID, user, host)
        XCTAssertTrue(CFPreferencesSynchronize(applicationID, user, host))
        notify()
        let mode = CFPreferencesCopyValue(key, applicationID, user, host) as? NSNumber
        XCTAssertEqual(mode?.intValue, 3)
        XCTAssertTrue(try Self.keyboardAccessInFreshProcess(directory: directory),
                      "A fresh AppKit process reads enabled button navigation.")
        waitUntil("AppKit enables keyboard navigation through buttons") {
            _ = CFPreferencesAppSynchronize(kCFPreferencesCurrentApplication)
            return NSApplication.shared.isFullKeyboardAccessEnabled
        }
    }

    private static func keyboardAccessInFreshProcess(directory: URL) throws -> Bool {
        // The UI test runner can retain its previous AppKit keyboard-navigation mode.
        let marker = "time-tracker-keyboard-access="
        let source = "import AppKit\nprint(\"\(marker)\" + (NSApplication.shared.isFullKeyboardAccessEnabled ? \"1\" : \"0\"))\n"
        let log = directory.appendingPathComponent("keyboard-\(UUID().uuidString).log")
        let child = try ManagedProcess(executable: URL(fileURLWithPath: "/usr/bin/xcrun"),
                                       arguments: ["swift", "-e", source], log: log)
        defer { child.stop() }
        let output = String(decoding: try child.wait(seconds: 45), as: UTF8.self)
        let values = output.split(separator: "\n").filter { $0.hasPrefix(marker) }.map(String.init)
        guard values.count == 1 else {
            throw FixtureError("AppKit did not report its keyboard-navigation mode. See \(log.lastPathComponent).")
        }
        switch values[0] {
        case "\(marker)1": return true
        case "\(marker)0": return false
        default: throw FixtureError("AppKit reported an invalid keyboard-navigation mode. See \(log.lastPathComponent).")
        }
    }

    private func assertMinutePrecision(_ timestamp: String, file: StaticString = #filePath, line: UInt = #line) {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let parsed = formatter.date(from: timestamp) ?? ISO8601DateFormatter().date(from: timestamp)
        guard let date = parsed else { XCTFail("Invalid saved timestamp \(timestamp)", file: file, line: line); return }
        XCTAssertEqual(date.timeIntervalSince1970.truncatingRemainder(dividingBy: 60), 0,
                       accuracy: 0.001, file: file, line: line)
    }
}
