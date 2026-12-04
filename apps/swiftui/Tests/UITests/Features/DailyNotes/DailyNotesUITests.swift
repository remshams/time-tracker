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
            waitForPasteboard("Written task\t30m\t\"Line one\nLine two\"\nMissing task\t0m\t")
            XCTAssertTrue(element("toast").waitForExistence(timeout: timeout))

            NSPasteboard.general.clearContents()
            app.typeKey("c", modifierFlags: [.command, .shift])
            waitForPasteboard("Written task\t30m\t\"Line one\nLine two\"\nMissing task\t0m\t")

            // A hidden row copy button is left out or disabled, so keyboard focus skips it.
            let copyRow = element("daily-notes.copy-row.\(missing.id)")
            XCTAssertFalse(copyRow.exists && copyRow.isEnabled)
            noteRow(missing).hover()
            waitUntil("The row copy button is enabled while the row is hovered") { copyRow.exists && copyRow.isEnabled }
            copyRow.click()
            waitForPasteboard("0m\t")
        }
    }

    func testTheRowCopyMenuCopiesTheRowOrTheNote() throws {
        let task = try fixture.create("Written task")
        try completedToday(task, duration: 1_800)
        try fixture.setNote(task, "Said \"hi\"")
        withRestoredClipboard {
            launch()
            openNotesPage()
            let copyRow = element("daily-notes.copy-row.\(task.id)")
            XCTAssertTrue(noteRow(task).waitForExistence(timeout: timeout))
            noteRow(task).hover()
            waitUntil("The row copy button is enabled while the row is hovered") { copyRow.exists && copyRow.isEnabled }
            copyRow.click()
            waitForPasteboard("30m\t\"Said \"\"hi\"\"\"")

            copyRow.rightClick()
            let copyFullRow = app.menuItems["Copy Row"]
            XCTAssertTrue(copyFullRow.waitForExistence(timeout: timeout), "Right-clicking the button opens its menu.")
            XCTAssertTrue(app.menuItems["Copy Time and Note"].exists)
            copyFullRow.click()
            waitForPasteboard("Written task\t30m\t\"Said \"\"hi\"\"\"")

            noteRow(task).hover()
            waitUntil("The row copy button is enabled again") { copyRow.exists && copyRow.isEnabled }
            copyRow.rightClick()
            let copyNote = app.menuItems["Copy Note"]
            XCTAssertTrue(copyNote.waitForExistence(timeout: timeout))
            copyNote.click()
            waitForPasteboard("\"Said \"\"hi\"\"\"")
        }
    }

    func testReturnContinuesAndEndsAList() throws {
        let task = try fixture.create("Code review")
        try completedToday(task)
        launch()
        openNotesPage()
        let text = noteText(task)
        XCTAssertTrue(text.waitForExistence(timeout: timeout))
        text.click()
        let editor = noteEditor(task)
        XCTAssertTrue(editor.waitForExistence(timeout: timeout))
        editor.typeText("- Fixed tests")
        app.typeKey(.return, modifierFlags: [])
        editor.typeText("Wrote docs")
        app.typeKey(.return, modifierFlags: [])
        // Return on an item with only the marker ends the list and leaves the cursor on that empty line.
        app.typeKey(.return, modifierFlags: [])
        editor.typeText("Done")
        XCTAssertEqual(editor.value as? String, "- Fixed tests\n- Wrote docs\nDone")
        app.typeKey(.return, modifierFlags: .command)
        waitForStoredNote(task, "- Fixed tests\n- Wrote docs\nDone")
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
