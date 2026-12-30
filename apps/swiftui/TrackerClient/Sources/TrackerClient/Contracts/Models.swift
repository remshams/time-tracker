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

nonisolated public struct TaskListResources: Decodable, Equatable, Sendable {
    public let tasks: [TaskItem]
    /// Every project, archived ones included. They come from the same read as the tasks.
    public let projects: [ProjectItem]
    /// The running worklog, or `nil` while no timer runs.
    public let active: WorklogItem?

    public init(tasks: [TaskItem], projects: [ProjectItem], active: WorklogItem?) {
        self.tasks = tasks
        self.projects = projects
        self.active = active
    }

    private enum CodingKeys: String, CodingKey { case tasks, projects, active }

    // The synthesized initializer would read a missing `active` as "no timer runs".
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        tasks = try values.decode([TaskItem].self, forKey: .tasks)
        projects = try values.decode([ProjectItem].self, forKey: .projects)
        active = try values.decode(WorklogItem?.self, forKey: .active)
    }
}

nonisolated public struct TaskListTotalsRefresh: Decodable, Equatable, Sendable {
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
    /// The task's project, or `nil` without one.
    public let projectId: String?

    public init(id: String, name: String, archived: Bool, latestStart: String?, projectId: String? = nil) {
        self.id = id
        self.name = name
        self.archived = archived
        self.latestStart = latestStart
        self.projectId = projectId
    }
}

/// A project that tasks can belong to. An archived one keeps its tasks but takes no new ones.
nonisolated public struct ProjectItem: Decodable, Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let archived: Bool
    /// Whether tasks can be created in the project or moved to it.
    public var takesTasks: Bool { !archived }

    public init(id: String, name: String, archived: Bool) {
        self.id = id
        self.name = name
        self.archived = archived
    }
}

/// The project that a search for active tasks is limited to.
nonisolated public enum SearchedProject: Equatable, Sendable {
    /// No project is picked, so a task is also found through its project's name.
    case any
    /// Only the tasks without a project.
    case withoutProject
    /// Only the tasks of the project with this ID.
    case project(String)
}

nonisolated public struct ProjectCommandResult: Decodable, Equatable, Sendable {
    public let project: ProjectItem

    public init(project: ProjectItem) {
        self.project = project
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

/// How far apart Quick Track's suggested switch times are, in minutes. Settings changes it. The Rust core's
/// `SwitchTimeInterval` accepts these four values and no others (ADR 0057).
nonisolated public enum SwitchTimeInterval: Int, CaseIterable, Identifiable, Sendable {
    case five = 5
    case ten = 10
    case fifteen = 15
    case thirty = 30

    /// The interval before the user picks one.
    public static let standard = Self.fifteen

    public var id: Self { self }

    public var title: String { "Every \(rawValue) minutes" }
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
    public var errorDescription: String? { message }
    /// Whether the tracker is unavailable or speaks another protocol, unlike a tracker that answered with a refusal.
    var isConnectionFailure: Bool { kind == "unavailable" || kind == "protocol" }

    public init(message: String, kind: String = "general", uncertain: Bool = false) {
        self.message = message
        self.kind = kind
        self.uncertain = uncertain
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

/// The chosen start and end of a correction as the Rust core stores them, or `nil` for an unchanged time.
nonisolated public struct WorklogGapTimes: Decodable, Equatable, Sendable {
    public let start: String?
    public let end: String?

    public init(start: String?, end: String?) {
        self.start = start
        self.end = end
    }
}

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
