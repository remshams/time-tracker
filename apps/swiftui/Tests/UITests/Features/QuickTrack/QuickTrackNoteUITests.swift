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
        XCTAssertTrue(element("quick-track.note.\(written.id).written").waitForExistence(timeout: timeout))
        XCTAssertTrue(element("quick-track.note.\(missing.id).missing").exists)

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
        XCTAssertTrue(element("quick-track.note.\(missing.id).written").waitForExistence(timeout: timeout))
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

    func testCommandDCopiesTheRowAndTheOtherCopyKeysStillWork() throws {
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
            waitForPasteboard("Sprint planning\t45m\tEstimated the epics")
            XCTAssertTrue(element("toast").waitForExistence(timeout: timeout))
            app.typeKey("c", modifierFlags: .command)
            waitForPasteboard("Sprint planning")
            app.typeKey("s", modifierFlags: .command)
            waitForPasteboard("45m")
            app.typeKey("t", modifierFlags: .command)
            waitUntil("⌘T copies the exact duration") {
                NSPasteboard.general.string(forType: .string)?.hasPrefix("45m") == true
            }
        }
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
            waitForPasteboard("Code review\t1h 30m\tReviewed the PR")
            waitForStoredNote(task, "Reviewed the PR")
        }
    }
}

@MainActor
final class ServerQuickTrackNoteUITests: QuickTrackNoteUITests {
    override var fixtureSource: TrackerFixture.Source { .server }
}
