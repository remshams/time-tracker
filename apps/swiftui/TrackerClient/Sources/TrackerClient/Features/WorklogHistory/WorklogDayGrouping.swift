import Foundation

/// The request for `tt_bridge_worklog_days`.
struct WorklogDaysRequest: Codable, Equatable {
    struct Worklog: Codable, Equatable {
        let id: String
        let start: String
        let end: String?
    }

    /// The worklogs in history order. A worklog without an end runs until `now`.
    let worklogs: [Worklog]
    /// An IANA time zone name, such as "Europe/Berlin".
    let timeZone: String
    let now: String
    /// Hides the oldest day's total, which is partial while older worklogs are unloaded.
    let hasOlder: Bool
}

/// The Rust core's worklog days: one segment for each local day a worklog touches, the days newest first, and the hour
/// axis that fits every segment (ADR 0049). It leaves out the fields the window doesn't use.
struct WorklogDayGrouping: Codable, Equatable {
    struct Day: Codable, Equatable {
        /// The local date, such as "2026-11-18".
        let date: String
        /// 0 for today, 1 for yesterday, negative for a future date.
        let daysAgo: Int
        /// `nil` for the oldest day while older worklogs are unloaded.
        let totalSeconds: Int?
        /// Newest start first.
        let segments: [Segment]
    }

    struct Segment: Codable, Equatable {
        let worklogId: String
        /// "<worklog id>@<local date>", unique within the history.
        let key: String
        /// Wall-clock hours on the day, 24 at the next midnight.
        let startHour: Double
        let endHour: Double
        let seconds: Int
        /// Whole seconds from the worklog's start to the segment's start.
        let offsetSeconds: Int
        let continuesBefore: Bool
        /// Only the last segment of the running worklog runs.
        let running: Bool
    }

    struct Axis: Codable, Equatable {
        let startHour: Int
        let endHour: Int
    }

    let days: [Day]
    let axis: Axis

    /// Groups `worklogs` in `timeZone` at `now`.
    static func group(
        _ worklogs: [WorklogItem], hasOlder: Bool, timeZone: TimeZone, now: Date, rules: any WorklogRules
    ) throws -> WorklogDayGrouping {
        try askWorklogRules(
            rules.worklogDays,
            WorklogDaysRequest(
                worklogs: worklogs.map { WorklogDaysRequest.Worklog(id: $0.id, start: $0.start, end: $0.end) },
                timeZone: timeZone.identifier, now: formatTimestamp(now), hasOlder: hasOlder))
    }
}
