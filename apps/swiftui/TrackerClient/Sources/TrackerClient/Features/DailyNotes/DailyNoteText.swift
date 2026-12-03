import Foundation

/// The text rules of a daily note that the editors show before a save. The core enforces the same rules (ADR 0047): it
/// trims the text, uses `\n` line endings and stores at most 2,000 Unicode scalars. Counting scalars, not characters,
/// keeps the counter in step with the core.
public enum DailyNoteText {
    /// The most Unicode scalars a note may have.
    public static let limit = 2_000
    /// The editor shows its counter from this many scalars on.
    public static let counterThreshold = 1_900

    /// The text as the core stores it: `\n` line endings, without leading or trailing whitespace.
    public static func normalized(_ text: String) -> String {
        text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The number of Unicode scalars the core counts for `text`.
    public static func length(_ text: String) -> Int {
        normalized(text).unicodeScalars.count
    }

    /// The counter under the editor, such as "1,986 / 2,000", or `nil` below the threshold.
    public static func counterText(_ text: String) -> String? {
        let count = length(text)
        guard count >= counterThreshold else { return nil }
        return "\(grouped(count)) / \(grouped(limit))"
    }

    /// Why a save of a too long note is refused, such as "A note can have at most 2,000 characters.".
    public static var limitMessage: String { "A note can have at most \(grouped(limit)) characters." }

    /// Whether the core would reject `text` as too long.
    public static func isTooLong(_ text: String) -> Bool {
        length(text) > limit
    }

    /// Groups thousands with a comma, independent of the locale, so the counter reads like the design.
    private static func grouped(_ value: Int) -> String {
        let digits = String(value)
        var result = ""
        for (index, digit) in digits.enumerated() {
            if index > 0 && (digits.count - index) % 3 == 0 { result.append(",") }
            result.append(digit)
        }
        return result
    }
}
