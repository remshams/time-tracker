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
    var cells: [String] { cells(note: DayCopyFormatter.noteCell) }

    /// The three cells as a preview shows them: like the pasted cells, but the note keeps its line breaks and has no
    /// quotes around it.
    public var previewCells: [String] { cells(note: DayCopyFormatter.cell) }

    private func cells(note format: (String) -> String) -> [String] {
        [DayCopyFormatter.cell(name), duration, note.map(format) ?? ""]
    }

    /// The text a copy in `format` puts on the pasteboard: its cells separated by tabs.
    public func text(_ format: RowCopyFormat) -> String {
        format.cells(of: cells).joined(separator: "\t")
    }

    /// The preview cells of the default copy with an arrow between them, for showing what a copy pastes, such as
    /// "1h 30m ⇥ Reviewed the PR". A row without a note ends after its duration.
    var previewText: String {
        let cells = RowCopyFormat.timeAndNote.cells(of: previewCells)
        return (note == nil ? cells.dropLast() : cells).joined(separator: " \u{21E5} ")
    }
}

/// What a copy of one row puts on the pasteboard. A click on a row's copy button and ⌘D in Quick Track copy the time
/// and note; the button's menu offers all three.
public enum RowCopyFormat: CaseIterable, Sendable {
    /// `rounded duration ⇥ note`, for a spreadsheet row whose task cell is already filled.
    case timeAndNote
    /// `task ⇥ rounded duration ⇥ note`, one row as "Copy day" writes it.
    case taskTimeAndNote
    /// The note cell alone.
    case note

    /// Whether a copy in this format has something to copy for a row with `note`: the note alone needs a note.
    public func canCopy(note: String?) -> Bool {
        self != .note || note != nil
    }

    public var title: String {
        switch self {
        case .timeAndNote: return "Copy Time and Note"
        case .taskTimeAndNote: return "Copy Row"
        case .note: return "Copy Note"
        }
    }

    /// The confirmation after a copy of `taskName`'s row, such as "Copied the time and note of Review."
    func toast(taskName: String) -> String {
        switch self {
        case .timeAndNote: return "Copied the time and note of \(taskName)."
        case .taskTimeAndNote: return "Copied the row of \(taskName)."
        case .note: return "Copied the note of \(taskName)."
        }
    }

    fileprivate func cells(of cells: [String]) -> ArraySlice<String> {
        switch self {
        case .timeAndNote: return cells.dropFirst()
        case .taskTimeAndNote: return cells[...]
        case .note: return cells.suffix(1)
        }
    }
}

/// Writes the rows a day copy puts on the pasteboard, in the format the desktop clients share (ADR 0047): one line
/// per task with the cells `name ⇥ rounded duration ⇥ note`, and no line break after the last row.
enum DayCopyFormatter {
    static func day(_ rows: [DayCopyRow]) -> String {
        rows.map { $0.text(.taskTimeAndNote) }.joined(separator: "\n")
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
        // A CRLF is one Character, and so is a quote with a combining mark, so the scalars decide. A line or paragraph
        // separator is a line break, copied as `\n` like the Omarchy app does (ADR 0047).
        let scalars = cell(text).unicodeScalars.map { $0 == "\u{2028}" || $0 == "\u{2029}" ? "\n" : $0 }
        let cell = String(String.UnicodeScalarView(scalars))
        guard scalars.contains(where: { $0 == "\n" || $0 == "\r" || $0 == "\"" }) else { return cell }
        var quoted = String.UnicodeScalarView()
        for scalar in scalars {
            if scalar == "\"" { quoted.append("\"") }
            quoted.append(scalar)
        }
        return "\"" + String(quoted) + "\""
    }
}
