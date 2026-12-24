import XCTest

@MainActor
extension TrackerUITestCase {
    /// Opens the worklog's context menu once `available` shows as enabled in it. The menu reads the dialogs' state when
    /// it opens, so a menu that opened too early closes and opens again.
    func openWorklogMenu(_ log: FixtureWorklog, until available: String, file: StaticString = #filePath,
                         line: UInt = #line) {
        let row = element("worklog-history.row.\(log.id)")
        XCTAssertTrue(row.waitForExistence(timeout: timeout), file: file, line: line)
        let item = app.menuItems[available]
        let deadline = Date().addingTimeInterval(timeout)
        repeat {
            row.rightClick()
            if item.waitForExistence(timeout: 2), item.isEnabled { return }
            app.typeKey(.escape, modifierFlags: [])
        } while Date() < deadline
        XCTFail("\(available) did not become available in the worklog menu.", file: file, line: line)
    }

    func openWorklogAction(_ log: FixtureWorklog, title: String, sheetID: String) {
        openWorklogMenu(log, until: title)
        app.menuItems[title].click()
        XCTAssertTrue(element(sheetID).waitForExistence(timeout: timeout))
    }

    func openCorrection(_ log: FixtureWorklog) {
        openWorklogAction(log, title: "Edit times...", sheetID: "worklog-correction.start")
    }

    func openMove(_ log: FixtureWorklog) {
        openWorklogAction(log, title: "Move to task...", sheetID: "worklog-move.search")
    }

    func openSplit(_ log: FixtureWorklog) {
        openWorklogAction(log, title: "Split...", sheetID: "worklog-split.time")
    }

    /// A duration as VoiceOver reads it in the window, such as "1 hour, 4 minutes". Seconds count only under a minute.
    func spokenDuration(_ seconds: Int) -> String {
        guard seconds >= 60 else { return "\(seconds) second\(seconds == 1 ? "" : "s")" }
        let hours = seconds / 3600
        let minutes = seconds / 60 % 60
        let parts = [
            hours > 0 ? "\(hours) hour\(hours == 1 ? "" : "s")" : nil,
            minutes > 0 ? "\(minutes) minute\(minutes == 1 ? "" : "s")" : nil,
        ]
        return parts.compactMap { $0 }.joined(separator: ", ")
    }

    /// Tabs to the minute of a dialog's first date picker, which has the focus when the dialog opens. The en_US picker
    /// has the month, day, year and hour before it.
    func focusMinuteOfFirstPicker() {
        for _ in 0..<4 { app.typeKey(.tab, modifierFlags: []) }
    }

    /// Clicks the middle of a button without waiting until it can be clicked. A date field passes a typed digit on by
    /// itself after about a second, so a slower click wouldn't show whether the button takes the digit over.
    func clickAtOnce(_ button: XCUIElement) {
        button.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()
    }

    /// The start of a clock hour in the Mac's time zone, so a typed minute stays in that hour.
    static func hourStart(hoursAgo: Int) -> Date {
        let hour = Calendar.current.dateInterval(of: .hour, for: Date())!.start
        return hour.addingTimeInterval(TimeInterval(-3600 * hoursAgo))
    }

    func stepMinute(_ identifier: String, direction: XCUIKeyboardKey = .upArrow) {
        let picker = element(identifier)
        // The en_US picker exposes one element; its minute segment precedes AM/PM and the stepper.
        picker.coordinate(withNormalizedOffset: CGVector(dx: 0.70, dy: 0.5)).click()
        picker.typeKey(direction, modifierFlags: [])
        // Move past AM/PM to commit the edited segment without submitting the sheet.
        app.typeKey(.tab, modifierFlags: [])
        app.typeKey(.tab, modifierFlags: [])
    }
}
