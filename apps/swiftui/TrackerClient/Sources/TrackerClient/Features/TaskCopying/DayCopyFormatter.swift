import Foundation

/// One spreadsheet row of a copied day: the task, its rounded time today and its note.
public struct DayCopyRow: Equatable, Sendable {
    public let name: String
    /// The rounded duration, such as "1h 30m".
    public let duration: String
    /// The note, or `nil` when the task has none. Its cell then stays empty.
    public let note: String?

    init(name: String, duration: String, note: String?) {
        self.name = name
        self.duration = duration
        self.note = note
    }

    /// The three cells as they're pasted. Tabs become spaces, so they can't start a new cell. A note with a line break
    /// or a double quote is quoted, so it stays in one cell.
    var cells: [String] {
        [DayCopyFormatter.cell(name), duration, note.map(DayCopyFormatter.noteCell) ?? ""]
    }

    /// The three cells as a preview shows them: like the pasted cells, but the note keeps its line breaks and has no
    /// quotes around it.
    public var previewCells: [String] {
        [DayCopyFormatter.cell(name), duration, note.map(DayCopyFormatter.cell) ?? ""]
    }

    /// The text a copy in `format` puts on the pasteboard: its cells separated by tabs.
    public func text(_ format: RowCopyFormat) -> String {
        format.cells(of: cells).joined(separator: "\t")
    }

    /// The preview cells of `format` with arrows between them, for showing what a copy pastes, such as
    /// "1h 30m ⇥ Reviewed the PR". A row without a note ends after its duration.
    func previewText(_ format: RowCopyFormat) -> String {
        let cells = format.cells(of: previewCells)
        return (note == nil ? cells.dropLast() : cells).joined(separator: " \u{21E5} ")
    }
}

/// What a copy of one row puts on the pasteboard. A click on a row's copy button and ⌘D in Quick Track copy the time
/// and note; the button's menu offers all three.
public enum RowCopyFormat: CaseIterable, Sendable {
    /// `rounded duration ⇥ note`, for a spreadsheet row whose task cell is already filled.
    case timeAndNote
    /// `task ⇥ rounded duration ⇥ note`, one row as "Copy day" writes it.
    case row
    /// The note cell alone.
    case note

    public var title: String {
        switch self {
        case .timeAndNote: return "Copy Time and Note"
        case .row: return "Copy Row"
        case .note: return "Copy Note"
        }
    }

    /// The confirmation after a copy of `taskName`'s row, such as "Copied the time and note of Review."
    func toast(taskName: String) -> String {
        switch self {
        case .timeAndNote: return "Copied the time and note of \(taskName)."
        case .row: return "Copied the row of \(taskName)."
        case .note: return "Copied the note of \(taskName)."
        }
    }

    fileprivate func cells(of cells: [String]) -> ArraySlice<String> {
        switch self {
        case .timeAndNote: return cells.dropFirst()
        case .row: return cells[...]
        case .note: return cells.suffix(1)
        }
    }
}

/// Writes the rows a day copy puts on the pasteboard, in the format the desktop clients share (ADR 0047): one line
/// per task with the cells `name ⇥ rounded duration ⇥ note`, and no line break after the last row.
enum DayCopyFormatter {
    static func day(_ rows: [DayCopyRow]) -> String {
        rows.map { $0.text(.row) }.joined(separator: "\n")
    }

    /// The rounded duration of a copied row: the nearest quarter hour, or "0m" for a time it can't round.
    static func duration(_ duration: TimeInterval) -> String {
        TaskCopyFormatter.rounded(duration) ?? "0m"
    }

    fileprivate static func cell(_ text: String) -> String {
        text.replacingOccurrences(of: "\t", with: " ")
    }

    /// A note's cell. Spreadsheets such as Numbers read text in double quotes as one cell, line breaks included, and a
    /// doubled quote inside it as one quote.
    fileprivate static func noteCell(_ text: String) -> String {
        let cell = cell(text)
        guard cell.contains(where: { $0 == "\n" || $0 == "\"" }) else { return cell }
        return "\"" + cell.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }
}
