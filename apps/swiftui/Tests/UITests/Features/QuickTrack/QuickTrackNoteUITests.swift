import AppKit
import XCTest

@MainActor
class QuickTrackNoteUITests: TrackerUITestCase {
    func testRowsShowTheirNoteStateAndCommandEWritesANote() throws {
        let written = try fixture.create("Written task")
        let missing = try fixture.create("Missing task")
        try completedToday(written, duration: 1_800)
        try completedToday(missing, duration: 600)
        try fixture.setNote(written, "Done")
        launch()
        openQuickTrack()
        // A row is one accessibility element; its label names the note state.
        waitUntil("The rows name their note state") {
            self.quickTrackRow(written).label.contains(", has a note")
                && self.quickTrackRow(missing).label.contains(", no note yet")
        }

        quickTrackSearch.typeText("Missing")
        let row = quickTrackRow(missing)
        waitUntil("The match is highlighted") { row.exists && (row.value as? String) == "Highlighted" }
        app.typeKey("e", modifierFlags: .command)
        let editor = element("quick-track.note-editor")
        XCTAssertTrue(editor.waitForExistence(timeout: timeout), "⌘E opens the note card.")
        editor.typeText("Fixed the flaky test")
        // A static text exposes its text as its value on macOS.
        XCTAssertTrue((element("quick-track.note-copies-as").value as? String ?? "").contains("Fixed the flaky test"))
        app.typeKey(.return, modifierFlags: .command)
        waitForStoredNote(missing, "Fixed the flaky test")
        XCTAssertTrue(quickTrackSearch.waitForExistence(timeout: timeout), "Saving returns to the list.")
        waitUntil("The written note shows in the list") { self.quickTrackRow(missing).label.contains(", has a note") }
    }

    func testEscapeLeavesTheCardWithoutSaving() throws {
        let task = try fixture.create("Planning")
        try completedToday(task)
        launch()
        openQuickTrack()
        quickTrackSearch.typeText("Plan")
        let row = quickTrackRow(task)
        waitUntil("The match is highlighted") { row.exists && (row.value as? String) == "Highlighted" }
        app.typeKey("e", modifierFlags: .command)
        let editor = element("quick-track.note-editor")
        XCTAssertTrue(editor.waitForExistence(timeout: timeout))
        editor.typeText("Not kept")
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(quickTrackSearch.waitForExistence(timeout: timeout))
        XCTAssertNil(try fixture.notes().text(task))
    }

    func testCommandDCopiesTheTimeAndNoteAndTheOtherCopyKeysStillWork() throws {
        let task = try fixture.create("Sprint planning")
        try completedToday(task, duration: 2_700)
        try fixture.setNote(task, "Estimated\tthe epics")
        withRestoredClipboard {
            launch()
            openQuickTrack()
            quickTrackSearch.typeText("Sprint")
            let row = quickTrackRow(task)
            waitUntil("The match is highlighted") { row.exists && (row.value as? String) == "Highlighted" }
            app.typeKey("d", modifierFlags: .command)
            waitForPasteboard("45m\tEstimated the epics")
            XCTAssertTrue(element("toast").waitForExistence(timeout: timeout))
            app.typeKey("c", modifierFlags: .command)
            waitForPasteboard("Sprint planning")
            app.typeKey("s", modifierFlags: .command)
            waitForPasteboard("45m")
            // A cleared pasteboard makes sure ⌘T wrote the text and ⌘S's copy didn't just stay.
            NSPasteboard.general.clearContents()
            app.typeKey("t", modifierFlags: .command)
            waitForPasteboard("45m 0s")
        }
    }

    func testReturnOnTheCardContinuesAList() throws {
        let task = try fixture.create("Planning")
        try completedToday(task)
        launch()
        openQuickTrack()
        quickTrackSearch.typeText("Plan")
        let row = quickTrackRow(task)
        waitUntil("The match is highlighted") { row.exists && (row.value as? String) == "Highlighted" }
        app.typeKey("e", modifierFlags: .command)
        let editor = element("quick-track.note-editor")
        XCTAssertTrue(editor.waitForExistence(timeout: timeout))
        editor.typeText("- Estimated the epics")
        app.typeKey(.return, modifierFlags: [])
        editor.typeText("Split the stories")
        XCTAssertEqual(editor.value as? String, "- Estimated the epics\n- Split the stories")
        app.typeKey(.return, modifierFlags: .command)
        waitForStoredNote(task, "- Estimated the epics\n- Split the stories")
    }

    func testCommandDOnTheCardSavesAndCopies() throws {
        let task = try fixture.create("Code review")
        try completedToday(task, duration: 5_400)
        withRestoredClipboard {
            launch()
            openQuickTrack()
            quickTrackSearch.typeText("Code")
            let row = quickTrackRow(task)
            waitUntil("The match is highlighted") { row.exists && (row.value as? String) == "Highlighted" }
            app.typeKey("e", modifierFlags: .command)
            let editor = element("quick-track.note-editor")
            XCTAssertTrue(editor.waitForExistence(timeout: timeout))
            editor.typeText("Reviewed the PR")
            app.typeKey("d", modifierFlags: .command)
            waitForPasteboard("1h 30m\tReviewed the PR")
            waitForStoredNote(task, "Reviewed the PR")
        }
    }
}

@MainActor
final class ServerQuickTrackNoteUITests: QuickTrackNoteUITests {
    override var fixtureSource: TrackerFixture.Source { .server }
}
