import Foundation

/// The lists in a daily note. A line that starts with "- " is a list item. The note stays plain text: the editors and
/// the rows only indent an item's wrapped lines under its text, and Return in an editor continues or ends the list.
public enum DailyNoteList {
    /// The text that starts a list item.
    public static let marker = "- "

    /// One line of a note, as a row shows it.
    public struct Line: Equatable, Sendable {
        /// Whether the line is a list item. Its text then follows the marker.
        public let isItem: Bool
        /// The line without its marker.
        public let text: String
    }

    /// The lines of `note`, each list item without its marker.
    public static func lines(_ note: String) -> [Line] {
        note.split(separator: "\n", omittingEmptySubsequences: false).map { line in
            line.hasPrefix(marker)
                ? Line(isItem: true, text: String(line.dropFirst(marker.count)))
                : Line(isItem: false, text: String(line))
        }
    }

    /// The ranges of the list items in `text`, in UTF-16 offsets as `NSString` counts them, without their line breaks.
    public static func itemRanges(_ text: String) -> [NSRange] {
        let string = text as NSString
        var ranges: [NSRange] = []
        var start = 0
        while start <= string.length {
            let lineBreak = string.range(of: "\n", range: NSRange(location: start, length: string.length - start))
            let end = lineBreak.location == NSNotFound ? string.length : lineBreak.location
            let line = NSRange(location: start, length: end - start)
            if string.substring(with: line).hasPrefix(marker) { ranges.append(line) }
            start = end + 1
        }
        return ranges
    }

    /// A change Return makes to the text: `replacement` takes the place of `range`, in UTF-16 offsets. The cursor
    /// goes after the replacement.
    public struct Edit: Equatable, Sendable {
        public let range: NSRange
        public let replacement: String
    }

    /// What Return does with the cursor at `selection` in `text`, or `nil` when it only inserts a line break. At the end
    /// of a list item it starts the next item; on an item that holds only the marker it removes the marker, which ends
    /// the list and leaves an empty line.
    public static func returnEdit(_ text: String, selection: NSRange) -> Edit? {
        let string = text as NSString
        guard selection.length == 0, selection.location <= string.length else { return nil }
        let cursor = selection.location
        let lineStart = string.range(of: "\n", options: .backwards, range: NSRange(location: 0, length: cursor))
        let start = lineStart.location == NSNotFound ? 0 : lineStart.location + 1
        let lineBreak = string.range(of: "\n", range: NSRange(location: cursor, length: string.length - cursor))
        let end = lineBreak.location == NSNotFound ? string.length : lineBreak.location
        guard end == cursor else { return nil }
        let line = string.substring(with: NSRange(location: start, length: cursor - start))
        guard line.hasPrefix(marker) else { return nil }
        if line == marker { return Edit(range: NSRange(location: start, length: cursor - start), replacement: "") }
        return Edit(range: selection, replacement: "\n" + marker)
    }
}
