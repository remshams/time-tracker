import Foundation

nonisolated public struct TaskReportTotal: Decodable, Equatable, Sendable {
    public let taskId: String
    public let durationMicroseconds: Int64

    public init(taskId: String, durationMicroseconds: Int64) {
        self.taskId = taskId
        self.durationMicroseconds = durationMicroseconds
    }
}

nonisolated public struct TrackerReport: Decodable, Equatable, Sendable {
    public let rows: [TaskReportTotal]
    public let now: String?

    public init(rows: [TaskReportTotal], now: String? = nil) {
        self.rows = rows
        self.now = now
    }
}

nonisolated public struct ResourceObservation<Value: Decodable & Equatable & Sendable>: Decodable, Equatable, Sendable {
    public let value: Value

    public init(value: Value) {
        self.value = value
    }
}

public typealias TaskCatalogObservation = ResourceObservation<[TaskItem]>
public typealias TrackingObservation = ResourceObservation<WorklogItem?>

nonisolated public struct TaskListResources: Equatable, Sendable {
    public let catalog: TaskCatalogObservation
    public let tracking: TrackingObservation

    public init(catalog: TaskCatalogObservation, tracking: TrackingObservation) {
        self.catalog = catalog
        self.tracking = tracking
    }
}

nonisolated public struct TaskListTotalsRefresh: Equatable, Sendable {
    public let taskList: TaskListResources
    public let report: TrackerReport

    public init(taskList: TaskListResources, report: TrackerReport) {
        self.taskList = taskList
        self.report = report
    }
}

nonisolated public struct TaskCommandResult: Decodable, Equatable, Sendable {
    public let task: TaskItem

    public init(task: TaskItem) {
        self.task = task
    }
}

nonisolated public struct TrackingCommandResult: Decodable, Equatable, Sendable {
    public let active: WorklogItem?
    public let stopped: WorklogItem?
    public let didStop: Bool

    public init(active: WorklogItem?, stopped: WorklogItem? = nil, didStop: Bool = false) {
        self.active = active
        self.stopped = stopped
        self.didStop = didStop
    }
}

nonisolated public enum DailyTotalsStatus: String, Equatable, Sendable {
    case unavailable, loading, current, cached
}

nonisolated public struct TaskItem: Decodable, Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let archived: Bool
    public let latestStart: String?

    public init(id: String, name: String, archived: Bool, latestStart: String?) {
        self.id = id
        self.name = name
        self.archived = archived
        self.latestStart = latestStart
    }
}

nonisolated public struct WorklogItem: Decodable, Identifiable, Equatable, Sendable {
    public let id: String
    public let taskId: String
    public let start: String
    public let end: String?

    public init(id: String, taskId: String, start: String, end: String?) {
        self.id = id
        self.taskId = taskId
        self.start = start
        self.end = end
    }
}

nonisolated public struct HistoryPage: Decodable, Equatable, Sendable {
    public let worklogs: [WorklogItem]
    public let nextCursor: String?
    public let reset: Bool

    public init(worklogs: [WorklogItem], nextCursor: String?, reset: Bool) {
        self.worklogs = worklogs
        self.nextCursor = nextCursor
        self.reset = reset
    }
}

nonisolated public enum TaskTab: String, CaseIterable, Hashable, Identifiable, Sendable {
    case active = "Active"
    case archived = "Archived"
    public var id: Self { self }
}

/// Orders the task list, which the sidebar and the menu bar show. `TaskCatalog` holds the sorting.
nonisolated public enum TaskOrder: String, CaseIterable, Identifiable, Sendable {
    case newestFirst
    case oldestFirst
    case name

    public var id: Self { self }

    public var title: String {
        switch self {
        case .newestFirst: return "Most recently logged first"
        case .oldestFirst: return "Least recently logged first"
        case .name: return "By name"
        }
    }
}

nonisolated public enum ConnectionMode: String, CaseIterable, Codable, Identifiable, Sendable {
    case local
    case server
    public var id: Self { self }
    public var label: String { self == .local ? "Local database" : "Server" }
}

nonisolated public struct ConnectionSettings: Codable, Equatable, Sendable {
    public var mode: ConnectionMode
    public var serverURL: String
    public static let local = ConnectionSettings(mode: .local, serverURL: "")

    public init(mode: ConnectionMode, serverURL: String) {
        self.mode = mode
        self.serverURL = serverURL
    }
}

nonisolated public struct BridgeFailure: LocalizedError, Sendable {
    public let message: String
    public var kind: String
    public var uncertain: Bool
    public var requiresRefresh: Bool
    public var errorDescription: String? { message }
    /// The kind of a daily note save whose reviewed note no longer matches the stored one.
    public static let noteChangedKind = "note_changed"

    public init(
        message: String, kind: String = "general", uncertain: Bool = false,
        requiresRefresh: Bool = false
    ) {
        self.message = message
        self.kind = kind
        self.uncertain = uncertain
        self.requiresRefresh = requiresRefresh
    }
}

nonisolated public struct TrackingPreferences: Codable, Equatable, Sendable {
    public var pauseOnScreenLock: Bool

    public init(pauseOnScreenLock: Bool = false) {
        self.pauseOnScreenLock = pauseOnScreenLock
    }
}

public typealias TrackingPauseResult = TrackingCommandResult
public typealias TaskCreationResult = TaskCommandResult

nonisolated public struct WorklogCorrectionResult: Decodable, Equatable, Sendable {
    public let worklog: WorklogItem

    public init(worklog: WorklogItem) {
        self.worklog = worklog
    }
}

nonisolated public struct WorklogMoveCandidate: Decodable, Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String

    public init(id: String, name: String) {
        self.id = id
        self.name = name
    }
}

public typealias WorklogMoveResult = WorklogCorrectionResult
public typealias WorklogDeletionResult = WorklogCorrectionResult

/// One of the two adjacent worklogs a split creates. The raw value is the name the bridge takes.
nonisolated public enum WorklogSplitHalf: String, CaseIterable, Identifiable, Sendable {
    case earlier
    case later
    public var id: Self { self }
}

/// Moves one half of a split to another task in the same write.
nonisolated public struct WorklogSplitMove: Equatable, Sendable {
    public let half: WorklogSplitHalf
    public let destinationTaskID: String

    public init(half: WorklogSplitHalf, destinationTaskID: String) {
        self.half = half
        self.destinationTaskID = destinationTaskID
    }
}

/// The stored halves of a split. The earlier one keeps the original worklog's ID.
nonisolated public struct WorklogSplitResult: Decodable, Equatable, Sendable {
    public let earlier: WorklogItem
    public let later: WorklogItem

    public init(earlier: WorklogItem, later: WorklogItem) {
        self.earlier = earlier
        self.later = later
    }
}

/// A task's note for one local date. `text` is `nil` after a save deleted the note.
nonisolated public struct DailyNote: Decodable, Equatable, Sendable {
    public let taskId: String
    public let date: String
    public let text: String?

    public init(taskId: String, date: String, text: String?) {
        self.taskId = taskId
        self.date = date
        self.text = text
    }
}

nonisolated public struct InactiveTaskPreview: Decodable, Equatable, Sendable {
    public let asOf: String
    public let inactiveDays: Int
    public let tasks: [TaskItem]

    public init(asOf: String, inactiveDays: Int, tasks: [TaskItem]) {
        self.asOf = asOf
        self.inactiveDays = inactiveDays
        self.tasks = tasks
    }
}

nonisolated public struct InactiveTaskArchiveResult: Decodable, Equatable, Sendable {
    public let archivedCount: Int

    public init(archivedCount: Int) {
        self.archivedCount = archivedCount
    }
}
