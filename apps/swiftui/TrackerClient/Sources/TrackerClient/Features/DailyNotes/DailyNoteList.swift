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

    /// `text` with every CRLF and CR line break as LF, the break a note holds.
    public static func normalizingLineBreaks(_ text: String) -> String {
        (text as NSString)
            .replacingOccurrences(
                of: "\r\n", with: "\n", options: .literal,
                range: NSRange(location: 0, length: (text as NSString).length)
            )
            .replacingOccurrences(of: "\r", with: "\n", options: .literal)
    }

    /// The lines of `note`, each list item without its marker. Every line break `NSString` knows ends a line.
    public static func lines(_ note: String) -> [Line] {
        let string = note as NSString
        return lineRanges(note).map { range in
            let line = string.substring(with: range)
            return line.hasPrefix(marker)
                ? Line(isItem: true, text: String(line.dropFirst(marker.count)))
                : Line(isItem: false, text: line)
        }
    }

    /// The ranges of the list items in `text`, in UTF-16 offsets as `NSString` counts them, without their line breaks.
    public static func itemRanges(_ text: String) -> [NSRange] {
        let string = text as NSString
        return lineRanges(text).filter { string.substring(with: $0).hasPrefix(marker) }
    }

    /// The ranges of all lines of `text` without their line breaks. A text that ends in a line break ends in an empty
    /// line, and an empty text is one empty line.
    private static func lineRanges(_ text: String) -> [NSRange] {
        let string = text as NSString
        var ranges: [NSRange] = []
        var start = 0
        while true {
            var lineStart = 0
            var lineEnd = 0
            var contentsEnd = 0
            string.getLineStart(
                &lineStart, end: &lineEnd, contentsEnd: &contentsEnd, for: NSRange(location: start, length: 0))
            ranges.append(NSRange(location: lineStart, length: contentsEnd - lineStart))
            if lineEnd == contentsEnd { return ranges }
            start = lineEnd
        }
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
        var start = 0
        var lineEnd = 0
        var contentsEnd = 0
        string.getLineStart(&start, end: &lineEnd, contentsEnd: &contentsEnd, for: selection)
        guard contentsEnd == cursor else { return nil }
        let line = string.substring(with: NSRange(location: start, length: cursor - start))
        guard line.hasPrefix(marker) else { return nil }
        if line == marker { return Edit(range: NSRange(location: start, length: cursor - start), replacement: "") }
        return Edit(range: selection, replacement: "\n" + marker)
    }
}
