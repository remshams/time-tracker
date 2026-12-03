import AppKit
import XCTest

@MainActor
class DailyNotesUITests: TrackerUITestCase {
    func testTheSidebarLineCountsNotesAndOpensThePage() throws {
        let written = try fixture.create("Written task")
        let missing = try fixture.create("Missing task")
        let idle = try fixture.create("Idle task")
        try completedToday(written, duration: 1_800)
        try completedToday(missing)
        try fixture.setNote(written, "Shipped the parser")
        launch()
        // The line is one button; its count is in its accessibility value.
        XCTAssertTrue(notesLine.waitForExistence(timeout: timeout))
        waitUntil("The Notes line counts one of two notes") { self.notesLine.value as? String == "1 of 2 written" }
        openNotesPage()
        XCTAssertTrue(noteRow(written).waitForExistence(timeout: timeout))
        XCTAssertTrue(noteRow(missing).exists)
        XCTAssertFalse(noteRow(idle).exists, "A task without time today has no row.")
        XCTAssertTrue(noteSubtitle.hasSuffix("1 note missing"), noteSubtitle)
        XCTAssertEqual(noteText(written).label, "Shipped the parser")

        select(idle)
        waitUntil("Selecting a task closes the notes page") { !self.element("daily-notes.title").exists }
    }

    func testWritingANoteSavesItWithCommandReturn() throws {
        let task = try fixture.create("Code review")
        try completedToday(task)
        launch()
        openNotesPage()
        let text = noteText(task)
        XCTAssertTrue(text.waitForExistence(timeout: timeout))
        text.click()
        let editor = noteEditor(task)
        XCTAssertTrue(editor.waitForExistence(timeout: timeout))
        editor.typeText("Reviewed the PDF export PR")
        app.typeKey(.return, modifierFlags: .command)
        waitForStoredNote(task, "Reviewed the PDF export PR")
        waitUntil("The page shows every note written") { self.noteSubtitle.hasSuffix("All notes written") }
    }

    func testEscapeDiscardsAndTabMovesToTheNextTask() throws {
        let longer = try fixture.create("Longer task")
        let shorter = try fixture.create("Shorter task")
        try completedToday(longer, duration: 1_800)
        try completedToday(shorter, duration: 120)
        launch()
        openNotesPage()
        noteText(longer).click()
        XCTAssertTrue(noteEditor(longer).waitForExistence(timeout: timeout))
        noteEditor(longer).typeText("Thrown away")
        app.typeKey(.escape, modifierFlags: [])
        waitUntil("Escape closes the editor") { !self.noteEditor(longer).exists }
        XCTAssertNil(try fixture.notes().text(longer))

        noteText(longer).click()
        noteEditor(longer).typeText("First")
        app.typeKey(.tab, modifierFlags: [])
        XCTAssertTrue(noteEditor(shorter).waitForExistence(timeout: timeout), "Tab opens the next task's editor.")
        waitForStoredNote(longer, "First")
    }

    func testASaveOverAChangedNoteKeepsTheTextUntilReload() throws {
        let task = try fixture.create("Shared task")
        try completedToday(task)
        launch()
        openNotesPage()
        noteText(task).click()
        XCTAssertTrue(noteEditor(task).waitForExistence(timeout: timeout))
        try fixture.setNote(task, "From the other computer")
        noteEditor(task).typeText("Mine")
        app.typeKey(.return, modifierFlags: .command)
        let reload = element("daily-notes.reload")
        XCTAssertTrue(reload.waitForExistence(timeout: timeout), "The page explains the conflict.")
        XCTAssertEqual(noteEditor(task).value as? String, "Mine")
        XCTAssertEqual(try fixture.notes().text(task), "From the other computer")
        reload.click()
        waitUntil("Reload shows the stored note") { self.noteText(task).label == "From the other computer" }
    }

    func testCopyDayAndCopyRowWriteSpreadsheetRows() throws {
        let written = try fixture.create("Written task")
        let missing = try fixture.create("Missing task")
        try completedToday(written, duration: 1_800)
        try completedToday(missing, duration: 120)
        try fixture.setNote(written, "Line one\nLine two")
        withRestoredClipboard {
            launch()
            openNotesPage()
            let copyDay = element("daily-notes.copy-day")
            XCTAssertTrue(copyDay.waitForExistence(timeout: timeout))
            copyDay.click()
            waitForPasteboard("Written task\t30m\tLine one; Line two\nMissing task\t0m\t")
            XCTAssertTrue(element("toast").waitForExistence(timeout: timeout))

            NSPasteboard.general.clearContents()
            app.typeKey("c", modifierFlags: [.command, .shift])
            waitForPasteboard("Written task\t30m\tLine one; Line two\nMissing task\t0m\t")

            // A hidden row copy button is disabled, so keyboard focus skips it.
            let copyRow = element("daily-notes.copy-row.\(missing.id)")
            XCTAssertTrue(copyRow.waitForExistence(timeout: timeout))
            XCTAssertFalse(copyRow.isEnabled)
            noteRow(missing).hover()
            waitUntil("The row copy button is enabled while the row is hovered") { copyRow.isEnabled }
            copyRow.click()
            waitForPasteboard("Missing task\t0m\t")
        }
    }

    func testHoveringCopyDayPreviewsTheRowsAndTheClickStillCopies() throws {
        let task = try fixture.create("Written task")
        try completedToday(task, duration: 1_800)
        try fixture.setNote(task, "Done")
        withRestoredClipboard {
            launch()
            openNotesPage()
            let copyDay = element("daily-notes.copy-day")
            XCTAssertTrue(copyDay.waitForExistence(timeout: timeout))
            waitUntil("Copy day is enabled once the notes load") { copyDay.isEnabled }
            copyDay.hover()
            XCTAssertTrue(
                element("daily-notes.copy-preview").waitForExistence(timeout: timeout), "Hovering shows the preview.")
            // A preview that took the click, as a transient popover does, would leave the pasteboard unchanged.
            copyDay.click()
            waitForPasteboard("Written task\t30m\tDone")
        }
    }

    func testADayWithoutTrackedTimeHasNothingToCopy() throws {
        _ = try fixture.create("Idle task")
        launch()
        openNotesPage()
        XCTAssertTrue(element("daily-notes.empty").waitForExistence(timeout: timeout))
        XCTAssertFalse(element("daily-notes.copy-day").exists)
        XCTAssertEqual(notesLine.value as? String ?? "", "", "The progress hides while nothing was tracked.")
    }
}

@MainActor
final class ServerDailyNotesUITests: DailyNotesUITests {
    override var fixtureSource: TrackerFixture.Source { .server }
}
