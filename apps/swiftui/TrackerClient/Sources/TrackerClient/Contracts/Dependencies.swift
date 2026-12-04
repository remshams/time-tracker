import Foundation

public protocol ReportClient: Sendable {
    func refreshTaskListWithTotals(settings: ConnectionSettings, start: String, end: String, now: String)
        async throws -> TaskListTotalsRefresh
}

public protocol TrackerClient: Sendable {
    func openConfigured(_ settings: ConnectionSettings) async throws -> TaskListResources
    func test(_ settings: ConnectionSettings) async throws
    func connect(_ settings: ConnectionSettings) async throws -> TaskListResources
    func refreshTaskList(settings: ConnectionSettings) async throws -> TaskListResources
    func createTask(name: String, occurredAt: String) async throws -> TaskCreationResult
    func previewInactiveTasks(inactiveDays: Int, asOf: String) async throws -> InactiveTaskPreview
    func archiveInactiveTasks(preview: InactiveTaskPreview) async throws -> InactiveTaskArchiveResult
    func archiveTask(taskID: String, expectedName: String, occurredAt: String) async throws -> TaskCommandResult
    func unarchiveTask(taskID: String, occurredAt: String) async throws -> TaskCommandResult
    func renameTask(taskID: String, expectedName: String, name: String, occurredAt: String) async throws
        -> TaskCommandResult
    func correctWorklog(
        expected: WorklogItem, replacementStart: String, replacementEnd: String?,
        occurredAt: String
    ) async throws -> WorklogCorrectionResult
    func moveCandidates(sourceTaskID: String, query: String) async throws -> [WorklogMoveCandidate]
    /// The IDs of the active tasks whose names match `query`, most recent activity first (ADR 0009).
    func searchTasks(query: String) async throws -> [String]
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
}

/// Reads and saves daily notes: what was worked on for one task on one local date (ADR 0047). Dates are local
/// calendar dates as `YYYY-MM-DD`.
public protocol DailyNotesClient: Sendable {
    /// The notes stored for `date`.
    func dailyNotes(date: String) async throws -> [DailyNote]
    /// Stores `text` as the task's note for `date` while the stored note still equals `expectedText`, the note the
    /// user saw. `nil` expects no note, and `nil` text deletes the note. A changed note fails with the kind
    /// `note_changed`.
    func saveDailyNote(taskID: String, date: String, expectedText: String?, text: String?, occurredAt: String)
        async throws -> DailyNote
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

public protocol LastTrackedTaskRepository {
    func load(for settings: ConnectionSettings) -> String?
    func save(taskID: String, for settings: ConnectionSettings)
}
