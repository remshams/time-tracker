import Foundation

/// The values the menu bar shows, read from the stores in one pass.
///
/// The menu builds its content, label and live values from this snapshot. It contains only stored values, so
/// `Observations` sees every change that alters what the menu shows.
nonisolated public struct TrackerMenuInputs: Equatable, Sendable {
    public var connectionSettings: ConnectionSettings
    public var connectionStatusText: String
    public var isStale: Bool
    /// Whether the tracker sent its state since the app started.
    public var isConfirmed: Bool
    public var tasks: [TaskItem]
    public var projects: [ProjectItem]
    public var active: WorklogItem?
    public var elapsedSeconds: Int?
    public var trackingError: String?
    public var runningTaskName: String
    public var runningProjectName: String?
    public var autoPauseStatusText: String?
    public var canStopTracking: Bool
    public var startableTaskIDs: Set<String>
    public var dailyTotalsStatus: DailyTotalsStatus
    public var dayTotal: TimeInterval?
    public var totalsExplanation: String
    public var taskDurations: [String: TimeInterval]
    public var projectTotals: [ProjectDailyTotal]
    public var lastTrackedTaskID: String?

    // The text helpers are main-actor isolated because `DurationText` is.
    /// The running worklog's time as the menu shows it, or "Unavailable" before the tracker state is confirmed.
    @MainActor var elapsedText: DurationLineText {
        elapsedSeconds.map { DurationLineText(seconds: $0) } ?? DurationLineText(placeholder: "Unavailable")
    }

    /// The day's total as the menu shows it, marked while it's cached, or "Unavailable" while no total is known.
    @MainActor var dayTotalText: DurationLineText {
        dayTotal.map { DurationLineText(seconds: wholeSeconds($0), cached: dailyTotalsStatus == .cached) }
            ?? DurationLineText(placeholder: "Unavailable")
    }

    /// The task's time today as the menu shows it, or "-" while no duration is known.
    @MainActor func durationText(taskID: String) -> DurationLineText {
        taskDurations[taskID].map { DurationLineText(seconds: wholeSeconds($0)) } ?? DurationLineText(placeholder: "-")
    }

    /// The time today of the project `projectID`, or of the tasks without a project when it is `nil`, as the menu shows
    /// it, or "-" while no time is known.
    @MainActor func durationText(projectID: String?) -> DurationLineText {
        projectTotals.first { $0.projectID == projectID }.map { DurationLineText(seconds: $0.seconds) }
            ?? DurationLineText(placeholder: "-")
    }
}

/// The stores the menu bar reads.
///
/// `TrackingAvailability` decides whether tracking can start or stop. The names of the running task and its project are
/// computed here.
public struct TrackerMenuSources: Sendable {
    let catalog: TaskCatalogStore
    let projects: ProjectStore
    let connection: ConnectionStore
    let tracking: TrackingStore
    let dailyTotals: DailyTotalsStore
    let menuBar: MenuBarStore
    let automation: TrackingAutomationStore
    let availability: TrackingAvailability

    /// Reads every value the menu shows, so an `Observations` closure that calls this tracks all of them.
    func read() -> TrackerMenuInputs {
        TrackerMenuInputs(
            connectionSettings: connection.settings,
            connectionStatusText: connection.statusText,
            isStale: connection.stale,
            isConfirmed: connection.confirmed,
            tasks: catalog.tasks,
            projects: projects.projects,
            active: tracking.active,
            elapsedSeconds: tracking.elapsedSeconds,
            trackingError: tracking.error,
            runningTaskName: runningTaskName,
            runningProjectName: runningTask.flatMap { projects.project(of: $0)?.name },
            autoPauseStatusText: automation.statusText,
            canStopTracking: availability.canStop,
            startableTaskIDs: availability.startableTaskIDs,
            dailyTotalsStatus: dailyTotals.status,
            dayTotal: dailyTotals.dayTotal,
            totalsExplanation: dailyTotals.totalsExplanation,
            taskDurations: dailyTotals.taskDurations,
            projectTotals: dailyTotals.projectTotals,
            lastTrackedTaskID: menuBar.lastTrackedTaskID)
    }

    private var runningTaskName: String {
        guard connection.confirmed else { return "Waiting for tracker state" }
        guard tracking.active != nil else { return "No timer running" }
        return runningTask?.name ?? "Unknown task"
    }

    private var runningTask: TaskItem? {
        guard connection.confirmed, let active = tracking.active else { return nil }
        return catalog.tasks.first { $0.id == active.taskId }
    }
}
