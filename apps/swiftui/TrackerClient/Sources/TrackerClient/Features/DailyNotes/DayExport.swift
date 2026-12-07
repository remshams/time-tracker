import Foundation

/// One task of an exported day: its name, its time rounded to the quarter hour, and its note.
public struct DayExportRow: Equatable, Sendable {
    public let name: String
    /// The rounded time in hours, such as 1.25.
    public let hours: Double
    /// The note, or `nil` when the task has none.
    public let note: String?
}

/// The rows of one day as the export writes them, in the order of "Today's notes".
public struct DayExport: Equatable, Sendable {
    /// The local date, `YYYY-MM-DD`.
    public let date: String
    /// The start of the day, for headings.
    public let day: Date
    public let rows: [DayExportRow]

    public var totalHours: Double { rows.reduce(0) { $0 + $1.hours } }
}

/// The rounded time a note row shows, such as "1h 30m", or "0m" for a time it can't round.
func roundedDurationText(_ duration: TimeInterval) -> String {
    TaskCopyFormatter.rounded(duration) ?? "0m"
}

/// `duration` rounded to the nearest quarter hour, in hours.
func roundedHours(_ duration: TimeInterval) -> Double {
    guard duration.isFinite else { return 0 }
    return (max(0, duration) / 900).rounded(.toNearestOrAwayFromZero) / 4
}
