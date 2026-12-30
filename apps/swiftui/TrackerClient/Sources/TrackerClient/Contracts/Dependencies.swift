import Foundation

// Both client protocols are nonisolated, so an actor can implement them.

nonisolated public protocol ReportClient: Sendable {
    func refreshTaskListWithTotals(settings: ConnectionSettings, start: String, end: String, now: String)
        async throws -> TaskListTotalsRefresh
}

nonisolated public protocol TrackerClient: Sendable {
    func openConfigured(_ settings: ConnectionSettings) async throws -> TaskListResources
    func test(_ settings: ConnectionSettings) async throws
    func connect(_ settings: ConnectionSettings) async throws -> TaskListResources
    func refreshTaskList(settings: ConnectionSettings) async throws -> TaskListResources
    /// Creates a task in the project `projectID`, or in none when it is `nil`.
    func createTask(name: String, projectID: String?, occurredAt: String) async throws -> TaskCreationResult
    func createProject(name: String, occurredAt: String) async throws -> ProjectCommandResult
    /// Fails when the stored name differs from `expectedName`.
    func renameProject(projectID: String, expectedName: String, name: String, occurredAt: String) async throws
        -> ProjectCommandResult
    /// Moves a task to the project `projectID`, or to none when it is `nil`. Fails when the task's stored project
    /// differs from `expectedProjectID`, where `nil` expects none.
    func moveTask(taskID: String, expectedProjectID: String?, projectID: String?, occurredAt: String) async throws
        -> TaskCommandResult
    func previewInactiveTasks(inactiveDays: Int, asOf: String) async throws -> InactiveTaskPreview
    func archiveInactiveTasks(preview: InactiveTaskPreview) async throws -> InactiveTaskArchiveResult
    func archiveTask(taskID: String, expectedName: String, occurredAt: String) async throws -> TaskCommandResult
    func unarchiveTask(taskID: String, occurredAt: String) async throws -> TaskCommandResult
    func renameTask(taskID: String, expectedName: String, name: String, occurredAt: String) async throws
        -> TaskCommandResult
    /// The times to store for the chosen `start` and `end` of `worklog`. A whole minute in which the task's previous
    /// worklog ends or its next one starts becomes that instant.
    func closeWorklogGaps(worklog: WorklogItem, start: String?, end: String?) async throws -> WorklogGapTimes
    func correctWorklog(
        expected: WorklogItem, replacementStart: String, replacementEnd: String?,
        occurredAt: String
    ) async throws -> WorklogCorrectionResult
    /// The IDs of the active tasks in `project` that match `query`: equal names first, then other matching names, then,
    /// with `.any`, the tasks found through their project's name, each by recent activity
    /// (`search_active_tasks_in` in the Rust core).
    func searchTasks(query: String, project: SearchedProject) async throws -> [String]
    /// The IDs of the tasks to offer as destinations for a worklog of the source task that match `query`, in the order
    /// of `searchTasks` with `.any`.
    func moveCandidates(sourceTaskID: String, query: String) async throws -> [String]
    func moveWorklog(expected: WorklogItem, destinationTaskID: String) async throws -> WorklogMoveResult
    func splitWorklog(expected: WorklogItem, splitAt: String, move: WorklogSplitMove?, occurredAt: String) async throws
        -> WorklogSplitResult
    func deleteWorklog(expected: WorklogItem) async throws -> WorklogDeletionResult
    func startTracking(taskID: String, expectedActiveID: String?, occurredAt: String) async throws
        -> TrackingCommandResult
    func stopTracking(worklogID: String, occurredAt: String) async throws -> TrackingCommandResult
    func pauseTracking(worklogID: String, occurredAt: String) async throws -> TrackingPauseResult
    func resumeTracking(taskID: String, occurredAt: String) async throws -> TrackingCommandResult
    func history(taskID: String, cursor: String?) async throws -> HistoryPage
    /// The last 7 local days of `timeZone`, an IANA name, at `now`.
    func dayOverview(timeZone: String, now: String) async throws -> DayOverview
}

public protocol TrackerClock {
    var now: Date { get }
    var uptime: TimeInterval { get }
}

public protocol TrackerCancellation {
    func cancel()
}

public protocol TrackerScheduler {
    func schedule(
        after: TimeInterval, repeating: Bool, tolerance: TimeInterval,
        action: @escaping @MainActor () -> Void
    ) -> any TrackerCancellation
}

public protocol ConnectionSettingsRepository {
    func load() -> ConnectionSettings?
    func save(_ settings: ConnectionSettings)
}

public protocol TrackingPreferencesRepository {
    func load() -> TrackingPreferences
    func save(_ preferences: TrackingPreferences)
}

public protocol TaskOrderRepository {
    func load() -> TaskOrder
    func save(_ order: TaskOrder)
}

/// Remembers which groups of the sidebar are collapsed, by `TaskGroup.ID`.
public protocol CollapsedGroupsRepository {
    func load() -> Set<String>
    func save(_ groups: Set<String>)
}

/// Remembers the ID of the project that new tasks go to, or `nil` for none.
public protocol DefaultProjectRepository {
    func load() -> String?
    func save(_ projectID: String?)
}

public protocol SwitchTimeIntervalRepository {
    func load() -> SwitchTimeInterval
    func save(_ interval: SwitchTimeInterval)
}

/// The task that the menu bar remembers as last tracked, and what it compares the next task list with.
nonisolated public struct LastTrackedTask: Equatable, Sendable {
    public let taskID: String
    /// Each task's `latestStart` in the task list that this was recorded from. A later one counts as new
    /// tracking. Empty while none was saved yet.
    public let latestStarts: [String: String]

    public init(taskID: String, latestStarts: [String: String]) {
        self.taskID = taskID
        self.latestStarts = latestStarts
    }
}

public protocol LastTrackedTaskRepository {
    func load(for settings: ConnectionSettings) -> LastTrackedTask?
    func save(_ task: LastTrackedTask, for settings: ConnectionSettings)
}
