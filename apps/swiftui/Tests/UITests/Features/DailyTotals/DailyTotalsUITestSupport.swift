import AppKit
import XCTest

@MainActor
extension TrackerUITestCase {
    /// Adds a worklog of `duration` that ended shortly before now. Skips the test when today is too young to hold it,
    /// because a shorter worklog would break the durations and copied rows the test expects.
    @discardableResult
    func completedToday(_ task: FixtureTask, duration: TimeInterval = 61) throws -> FixtureWorklog {
        let now = Date()
        let startOfDay = Calendar.current.startOfDay(for: now)
        let available = now.timeIntervalSince(startOfDay)
        guard duration <= available / 2 else {
            throw XCTSkip("Today is too young for a \(Int(duration)) s worklog; run the test later in the day.")
        }
        let end = now.addingTimeInterval(-min(60, available / 4))
        return try fixture.completed(task, start: end.addingTimeInterval(-duration), end: end)
    }

    /// A duration as the main window shows it, `H:MM:SS` without a leading zero.
    func windowDuration(_ microseconds: Int64) -> String {
        let seconds = microseconds / 1_000_000
        return String(format: "%lld:%02lld:%02lld", seconds / 3600, seconds / 60 % 60, seconds % 60)
    }

    func exactTodayDuration(_ task: FixtureTask) throws -> String {
        let now = Date()
        let day = try XCTUnwrap(Calendar.current.dateInterval(of: .day, for: now))
        let report = try fixture.reports(start: day.start, end: day.end, at: now)
        let seconds = (report.rows.first { $0.task.id == task.id }?.durationMicroseconds ?? 0) / 1_000_000
        if seconds >= 3600 { return "\(seconds / 3600)h \(seconds / 60 % 60)m \(seconds % 60)s" }
        if seconds >= 60 { return "\(seconds / 60)m \(seconds % 60)s" }
        return "\(seconds)s"
    }
}
