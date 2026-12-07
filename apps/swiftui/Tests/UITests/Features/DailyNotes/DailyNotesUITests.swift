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

}

@MainActor
final class ServerDailyNotesUITests: DailyNotesUITests {
    override var fixtureSource: TrackerFixture.Source { .server }
}
