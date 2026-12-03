import Foundation

/// A task with time today and its note, as a row of "Today's notes" shows it.
public struct DailyNoteRow: Identifiable, Equatable, Sendable {
    public let taskID: String
    public let name: String
    public let archived: Bool
    /// The time today rounded to the quarter hour, such as "3h 15m". It changes only every few minutes, so a running
    /// task doesn't redraw the page each second.
    public let durationText: String
    public let isRunning: Bool
    /// The stored note, or `nil` while the task has none.
    public let note: String?

    public var id: String { taskID }
}

/// A note the user is writing. It keeps the date it was started on, so a save after midnight still goes to that day.
public struct DailyNoteDraft: Equatable, Sendable {
    public let taskID: String
    public let date: String
    /// The note the user saw when they started writing, or `nil` when there was none. The save sends it as the
    /// reviewed text.
    public let expectedText: String?
    public var text: String
    public var isSaving = false
    /// The note changed in another window or on another computer, so the save stored nothing.
    public var conflict = false
    /// Why the last save failed, as the tracker reported it.
    public var error: String?

    /// "1,986 / 2,000" once the text nears the limit.
    public var counterText: String? { DailyNoteText.counterText(text) }

    /// Whether saving would store the note the user started from.
    var isUnchanged: Bool { DailyNoteText.normalized(text) == (expectedText ?? "") }
}

/// The figures under the page title and in the sidebar's Notes line.
public struct DailyNotesSummary: Equatable, Sendable {
    /// The tasks with time today.
    public let total: Int
    /// The tasks among them with a note.
    public let written: Int
    /// Today's total rounded to the quarter hour, or `nil` while it isn't known.
    public let durationText: String?
    /// Whether the notes of the day have loaded. Until then the page doesn't count missing notes.
    public let notesLoaded: Bool

    public var missing: Int { total - written }
    /// Whether the progress shows: notes have loaded and something was tracked.
    public var showsProgress: Bool { notesLoaded && total > 0 }
    public var isComplete: Bool { notesLoaded && missing == 0 }

    /// The page subtitle after the date, such as "5h 30m · 1 note missing".
    public func subtitle(date: String) -> String {
        guard total > 0 else { return "\(date) · nothing tracked yet" }
        var parts = [date]
        if let durationText { parts.append(durationText) }
        if notesLoaded {
            parts.append(missing == 0 ? "All notes written" : "\(missing) \(missing == 1 ? "note" : "notes") missing")
        }
        return parts.joined(separator: " · ")
    }

    static let empty = DailyNotesSummary(total: 0, written: 0, durationText: nil, notesLoaded: false)
}

/// A short confirmation after a copy. Each copy gets a new ID, so copying the same text again shows it again.
public struct NoteToast: Equatable, Sendable {
    public let id: Int
    public let text: String
}

/// What the "Copy day" button would copy, for its preview.
public struct DailyNotesCopyPreview: Equatable, Sendable {
    public let rows: [DayCopyRow]

    /// One line per task without a note, such as "Code review has no note yet. Its note cell stays empty."
    public var missingLines: [String] {
        rows.filter { $0.note == nil }.map { "\($0.name) has no note yet. Its note cell stays empty." }
    }

    /// "Copies 3 rows", the preview's heading.
    public var heading: String { "Copies \(rowCount(rows.count))" }
}

func rowCount(_ count: Int) -> String {
    "\(count) \(count == 1 ? "row" : "rows")"
}
