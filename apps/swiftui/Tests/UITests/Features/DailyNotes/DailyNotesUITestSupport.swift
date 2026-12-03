import AppKit
import XCTest

/// Today's notes as `tt-cli notes get` returns them.
struct FixtureNotes: Decodable {
    let notes: [Note]

    struct Note: Decodable {
        let taskID: String
        let text: String
        enum CodingKeys: String, CodingKey {
            case taskID = "task_id"
            case text
        }
    }

    func text(_ task: FixtureTask) -> String? { notes.first { $0.taskID == task.id }?.text }
}

private struct FixtureSavedNote: Decodable {}

extension TrackerFixture {
    /// Writes `task`'s note for today through the CLI, as another window or computer would.
    func setNote(_ task: FixtureTask, _ text: String) throws {
        let _: FixtureSavedNote = try command(["notes", "set", task.id, text])
    }

    func notes() throws -> FixtureNotes {
        try command(["notes", "get"])
    }
}

@MainActor
extension TrackerUITestCase {
    var notesLine: XCUIElement { element("daily-notes.line") }
    /// The page subtitle. A static text exposes its text as its value on macOS, not as its label.
    var noteSubtitle: String { element("daily-notes.subtitle").value as? String ?? "" }

    func noteRow(_ task: FixtureTask) -> XCUIElement { element("daily-notes.row.\(task.id)") }
    func noteText(_ task: FixtureTask) -> XCUIElement { element("daily-notes.note.\(task.id)") }
    func noteEditor(_ task: FixtureTask) -> XCUIElement { element("daily-notes.editor.\(task.id)") }

    /// Opens "Today's notes" from the sidebar and waits for its title.
    func openNotesPage() {
        XCTAssertTrue(notesLine.waitForExistence(timeout: timeout), "The sidebar shows no Notes line.")
        notesLine.click()
        XCTAssertTrue(element("daily-notes.title").waitForExistence(timeout: timeout), "The notes page did not open.")
    }

    /// Waits until the CLI reads `text` as `task`'s note, or no note when `text` is `nil`.
    func waitForStoredNote(_ task: FixtureTask, _ text: String?) {
        waitUntil("\(task.name)'s stored note is \(text ?? "empty")") {
            (try? self.fixture.notes().text(task)) == text
        }
    }

    /// Waits until the general pasteboard holds `text`.
    func waitForPasteboard(_ text: String) {
        waitUntil("The pasteboard holds the copied rows") {
            NSPasteboard.general.string(forType: .string) == text
        }
    }
}
