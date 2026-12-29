import Foundation

/// The day overview as `tt_bridge_day_overview` returns it: the last 7 local days, oldest first, today last.
///
/// The Rust core cuts the worklogs at midnight, finds the gaps, sums the days and fits each day's axis (ADR 0049). The
/// client only names and draws them.
nonisolated public struct DayOverview: Decodable, Equatable, Sendable {
    public let days: [DayOverviewDay]

    public init(days: [DayOverviewDay]) {
        self.days = days
    }
}

/// One local day of the overview.
nonisolated public struct DayOverviewDay: Decodable, Identifiable, Equatable, Sendable {
    /// The local date, such as "2026-12-09".
    public let date: String
    public let totalSeconds: Int
    public let trackedSeconds: Int
    /// The untracked time between the day's first start and its last end, or now.
    public let untrackedSeconds: Int
    /// The first segment's start, or `nil` on a day without worklogs.
    public let firstStart: String?
    /// The last segment's end, or `nil` on a day without worklogs.
    public let lastEnd: String?
    public let axis: DayOverviewAxis
    /// The day's worklog parts, earliest first.
    public let segments: [DayOverviewSegment]
    /// The untracked stretches of at least a minute between the segments.
    public let gaps: [DayOverviewGap]
    /// Each task's time on the day, most time first.
    public let taskTotals: [DayOverviewTaskTotal]
    /// Each project's time on the day, most time first, and last the time without a project.
    public let projectTotals: [DayOverviewProjectTotal]

    public var id: String { date }

    public init(
        date: String, totalSeconds: Int, trackedSeconds: Int, untrackedSeconds: Int, firstStart: String?,
        lastEnd: String?, axis: DayOverviewAxis, segments: [DayOverviewSegment], gaps: [DayOverviewGap],
        taskTotals: [DayOverviewTaskTotal], projectTotals: [DayOverviewProjectTotal]
    ) {
        self.date = date
        self.totalSeconds = totalSeconds
        self.trackedSeconds = trackedSeconds
        self.untrackedSeconds = untrackedSeconds
        self.firstStart = firstStart
        self.lastEnd = lastEnd
        self.axis = axis
        self.segments = segments
        self.gaps = gaps
        self.taskTotals = taskTotals
        self.projectTotals = projectTotals
    }

    /// Whether the running worklog belongs to the total's task and ends on this day.
    public func isRunning(_ total: DayOverviewTaskTotal) -> Bool {
        segments.contains { $0.running && $0.taskId == total.taskId }
    }

    /// Whether the running worklog belongs to one of the project's tasks and ends on this day.
    public func isRunning(_ total: DayOverviewProjectTotal) -> Bool {
        segments.contains { $0.running && $0.projectId == total.projectId }
    }

    /// The totals of the project's tasks, most time first.
    public func taskTotals(in project: DayOverviewProjectTotal) -> [DayOverviewTaskTotal] {
        taskTotals.filter { $0.projectId == project.projectId }
    }
}

/// The whole hours a day's timeline covers, at least 08:00 to 18:00.
nonisolated public struct DayOverviewAxis: Decodable, Equatable, Sendable {
    public let startHour: Int
    public let endHour: Int

    public init(startHour: Int, endHour: Int) {
        self.startHour = startHour
        self.endHour = endHour
    }
}

/// One worklog's part on one day. A worklog that crosses midnight has a part on each day.
nonisolated public struct DayOverviewSegment: Decodable, Identifiable, Equatable, Sendable {
    public let worklogId: String
    /// `<worklog id>@<local date>`, unique across the overview.
    public let key: String
    public let taskId: String
    public let taskName: String
    public let taskArchived: Bool
    /// `nil` without a project.
    public let projectId: String?
    /// The part's start and end, cut at midnight.
    public let start: String
    public let end: String
    /// The whole worklog's start and end, which midnight doesn't cut. `worklogEnd` is `nil` while the worklog runs.
    public let worklogStart: String
    public let worklogEnd: String?
    /// Wall-clock hours on the day, 24 at the next midnight.
    public let startHour: Double
    public let endHour: Double
    public let seconds: Int
    /// Whole seconds from the worklog's start to the part's start, so the running part can tick between two reads as
    /// the worklog's elapsed seconds minus this offset.
    public let offsetSeconds: Int
    public let continuesBefore: Bool
    public let continuesAfter: Bool
    /// Whether the part ends now. Only the last part of the running worklog runs.
    public let running: Bool

    public var id: String { key }

    /// The whole worklog, as the worklog dialogs open it and their writes expect it.
    public var worklog: WorklogItem {
        WorklogItem(id: worklogId, taskId: taskId, start: worklogStart, end: worklogEnd)
    }

    public init(
        worklogId: String, key: String, taskId: String, taskName: String, taskArchived: Bool,
        projectId: String?, start: String, end: String, worklogStart: String, worklogEnd: String?, startHour: Double,
        endHour: Double, seconds: Int,
        offsetSeconds: Int, continuesBefore: Bool, continuesAfter: Bool, running: Bool
    ) {
        self.worklogId = worklogId
        self.key = key
        self.taskId = taskId
        self.taskName = taskName
        self.taskArchived = taskArchived
        self.projectId = projectId
        self.start = start
        self.end = end
        self.worklogStart = worklogStart
        self.worklogEnd = worklogEnd
        self.startHour = startHour
        self.endHour = endHour
        self.seconds = seconds
        self.offsetSeconds = offsetSeconds
        self.continuesBefore = continuesBefore
        self.continuesAfter = continuesAfter
        self.running = running
    }
}

/// Untracked time between two segments.
nonisolated public struct DayOverviewGap: Decodable, Identifiable, Equatable, Sendable {
    public let start: String
    public let end: String
    public let startHour: Double
    public let endHour: Double
    public let seconds: Int

    public var id: String { start }

    public init(start: String, end: String, startHour: Double, endHour: Double, seconds: Int) {
        self.start = start
        self.end = end
        self.startHour = startHour
        self.endHour = endHour
        self.seconds = seconds
    }
}

/// One task's time on one day. Archived tasks still count.
nonisolated public struct DayOverviewTaskTotal: Decodable, Identifiable, Equatable, Sendable {
    public let taskId: String
    public let taskName: String
    public let taskArchived: Bool
    /// `nil` without a project.
    public let projectId: String?
    public let seconds: Int

    public var id: String { taskId }

    public init(taskId: String, taskName: String, taskArchived: Bool, projectId: String?, seconds: Int) {
        self.taskId = taskId
        self.taskName = taskName
        self.taskArchived = taskArchived
        self.projectId = projectId
        self.seconds = seconds
    }
}

/// One project's time on one day, or the time of the tasks without a project.
nonisolated public struct DayOverviewProjectTotal: Decodable, Identifiable, Equatable, Sendable {
    /// `nil` for the tasks without a project.
    public let projectId: String?
    public let seconds: Int

    public var id: String? { projectId }

    public init(projectId: String?, seconds: Int) {
        self.projectId = projectId
        self.seconds = seconds
    }
}
