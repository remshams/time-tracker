import Foundation

/// One spreadsheet row of a copied day: the task, its rounded time today and its note.
public struct DayCopyRow: Equatable, Sendable {
    public let name: String
    /// The rounded duration, such as "1h 30m".
    public let duration: String
    /// The note, or `nil` when the task has none. Its cell then stays empty.
    public let note: String?

    public init(name: String, duration: String, note: String?) {
        self.name = name
        self.duration = duration
        self.note = note
    }

    /// The three cells as they're pasted. Tabs become spaces, so they can't start a new cell, and the note's line
    /// breaks become "; ", so it stays in one row.
    public var cells: [String] {
        [DayCopyFormatter.cell(name), duration, note.map(DayCopyFormatter.noteCell) ?? ""]
    }

    /// The text a copy puts on the pasteboard: the cells separated by tabs.
    public var text: String { DayCopyFormatter.row(self) }

    /// The cells with arrows between them, for showing what a copy pastes, such as
    /// "Code review ⇥ 1h 30m ⇥ Reviewed the PR". A row without a note ends after its duration.
    public var previewText: String {
        (note == nil ? Array(cells.prefix(2)) : cells).joined(separator: " \u{21E5} ")
    }
}

/// Writes the rows a day copy puts on the pasteboard, in the format the desktop clients share (ADR 0047): one line
/// per task with the cells `name ⇥ rounded duration ⇥ note`, and no line break after the last row.
enum DayCopyFormatter {
    static func row(_ row: DayCopyRow) -> String {
        row.cells.joined(separator: "\t")
    }

    static func day(_ rows: [DayCopyRow]) -> String {
        rows.map(row).joined(separator: "\n")
    }

    /// The rounded duration of a copied row: the nearest quarter hour, or "0m" while the time isn't known.
    static func duration(_ duration: TimeInterval?) -> String {
        TaskCopyFormatter.rounded(duration) ?? "0m"
    }

    static func cell(_ text: String) -> String {
        text.replacingOccurrences(of: "\t", with: " ")
    }

    static func noteCell(_ text: String) -> String {
        cell(text).replacingOccurrences(of: "\n", with: "; ")
    }
}
