import Foundation
import OSLog
import TrackerClient

nonisolated private let log = Logger(subsystem: "com.timetracker.swiftui", category: "bridge")

nonisolated private struct BridgeEnvelope<Value: Decodable>: Decodable {
    let data: Value?
    let error: String?
    let kind: String?
    let uncertain: Bool?
    let detail: String?
    private enum CodingKeys: String, CodingKey { case data, error, kind, uncertain, detail }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        data = values.contains(.data) ? .some(try values.decode(Value.self, forKey: .data)) : nil
        error = try values.decodeIfPresent(String.self, forKey: .error)
        kind = try values.decodeIfPresent(String.self, forKey: .kind)
        uncertain = try values.decodeIfPresent(Bool.self, forKey: .uncertain)
        detail = try values.decodeIfPresent(String.self, forKey: .detail)
    }

}

nonisolated private final class RustBridge {
    private var handle: OpaquePointer?

    init(settings: ConnectionSettings, localDatabasePath: String?) throws {
        var error: UnsafeMutablePointer<CChar>?
        let opened: OpaquePointer?
        if settings.mode == .server {
            opened = settings.serverURL.withCString { tt_bridge_open_remote($0, &error) }
        } else if let localDatabasePath {
            opened = localDatabasePath.withCString { tt_bridge_open_path($0, &error) }
        } else {
            opened = tt_bridge_open(&error)
        }
        defer { if let error { tt_bridge_string_free(error) } }
        guard let opened else {
            throw BridgeFailure(message: error.map { String(cString: $0) } ?? "Could not open the connection.")
        }
        handle = opened
    }

    deinit { close() }

    func close() {
        guard let handle else { return }
        self.handle = nil
        tt_bridge_close(handle)
    }

    private func decode<Value: Decodable>(
        _ pointer: UnsafeMutablePointer<CChar>?,
        protocolOnMalformed: Bool = false
    ) throws -> Value {
        func malformed(_ message: String) -> BridgeFailure {
            BridgeFailure(message: message, kind: protocolOnMalformed ? "protocol" : "general")
        }
        guard let pointer else { throw malformed("The tracker bridge returned no data.") }
        defer { tt_bridge_string_free(pointer) }
        let envelope: BridgeEnvelope<Value>
        do {
            envelope = try JSONDecoder().decode(BridgeEnvelope<Value>.self, from: Data(String(cString: pointer).utf8))
        } catch {
            guard protocolOnMalformed else { throw error }
            throw malformed("The tracker bridge returned an invalid result: \(error.localizedDescription)")
        }
        if let error = envelope.error {
            if let detail = envelope.detail {
                // The message leaves out the request URL and the cause. Private text would be unreadable in the log.
                log.error("\(detail, privacy: .public)")
            }
            throw BridgeFailure(
                message: error, kind: envelope.kind ?? "general",
                uncertain: envelope.uncertain ?? false)
        }
        guard let data = envelope.data else { throw malformed("The tracker bridge returned an empty result.") }
        return data
    }

    func testConnection() throws {
        nonisolated struct Compatibility: Decodable { let compatible: Bool }
        let _: Compatibility = try decode(tt_bridge_check_connection(handle))
    }

    func refreshTaskList() throws -> TaskListResources {
        try decode(tt_bridge_refresh_resources(handle))
    }

    func refreshTaskListWithTotals(start: String, end: String, now: String) throws -> TaskListTotalsRefresh {
        try start.withCString { start in
            try end.withCString { end in
                try now.withCString { now in
                    try decode(tt_bridge_refresh_totals(handle, start, end, now))
                }
            }
        }
    }

    func createTask(name: String, projectID: String?, occurredAt: String) throws -> TaskCreationResult {
        guard !name.utf8.contains(0) else {
            throw BridgeFailure(message: "Task names must not contain control characters.")
        }
        return try name.withCString { name in
            try withOptionalCString(projectID) { project in
                try occurredAt.withCString { instant in
                    try decode(
                        tt_bridge_create_task_in_project_at(handle, name, project, instant), protocolOnMalformed: true)
                }
            }
        }
    }

    func createProject(name: String, occurredAt: String) throws -> ProjectCommandResult {
        guard !name.utf8.contains(0) else {
            throw BridgeFailure(message: "Project names must not contain control characters.")
        }
        return try name.withCString { name in
            try occurredAt.withCString { instant in
                try decode(tt_bridge_create_project_at(handle, name, instant), protocolOnMalformed: true)
            }
        }
    }

    func renameProject(projectID: String, expectedName: String, name: String, occurredAt: String) throws
        -> ProjectCommandResult
    {
        guard !name.utf8.contains(0), !expectedName.utf8.contains(0) else {
            throw BridgeFailure(message: "Project names must not contain control characters.")
        }
        return try projectID.withCString { project in
            try expectedName.withCString { expected in
                try name.withCString { name in
                    try occurredAt.withCString { instant in
                        try decode(
                            tt_bridge_rename_project_with_expected_name_at(handle, project, expected, name, instant),
                            protocolOnMalformed: true)
                    }
                }
            }
        }
    }

    func moveTask(taskID: String, expectedProjectID: String?, projectID: String?, occurredAt: String) throws
        -> TaskCommandResult
    {
        try taskID.withCString { task in
            try withOptionalCString(expectedProjectID) { expected in
                try withOptionalCString(projectID) { project in
                    try occurredAt.withCString { instant in
                        try decode(
                            tt_bridge_move_task_to_project_at(handle, task, expected, project, instant),
                            protocolOnMalformed: true)
                    }
                }
            }
        }
    }

    func renameTask(taskID: String, expectedName: String, name: String, occurredAt: String) throws -> TaskCommandResult
    {
        guard !name.utf8.contains(0), !expectedName.utf8.contains(0) else {
            throw BridgeFailure(message: "Task names must not contain control characters.")
        }
        return try taskID.withCString { task in
            try expectedName.withCString { expected in
                try name.withCString { name in
                    try occurredAt.withCString { instant in
                        try decode(
                            tt_bridge_rename_task_with_expected_name_at(handle, task, expected, name, instant),
                            protocolOnMalformed: true)
                    }
                }
            }
        }
    }

    func previewInactiveTasks(inactiveDays: Int, asOf: String) throws -> InactiveTaskPreview {
        guard let days = UInt32(exactly: inactiveDays), days > 0, !asOf.utf8.contains(0) else {
            throw BridgeFailure(message: "The archive period or date is invalid.")
        }
        return try asOf.withCString {
            try decode(tt_bridge_preview_inactive_tasks_at(handle, days, $0), protocolOnMalformed: true)
        }
    }

    func archiveInactiveTasks(preview: InactiveTaskPreview) throws -> InactiveTaskArchiveResult {
        guard let days = UInt32(exactly: preview.inactiveDays), days > 0, !preview.asOf.utf8.contains(0) else {
            throw BridgeFailure(message: "The archive period or date is invalid.")
        }
        return try preview.asOf.withCString {
            try decode(tt_bridge_archive_inactive_tasks_at(handle, days, $0), protocolOnMalformed: true)
        }
    }

    func archiveTask(taskID: String, expectedName: String, occurredAt: String) throws -> TaskCommandResult {
        guard !expectedName.utf8.contains(0) else {
            throw BridgeFailure(message: "Task names must not contain control characters.")
        }
        return try taskID.withCString { task in
            try expectedName.withCString { expected in
                try occurredAt.withCString { instant in
                    try decode(
                        tt_bridge_archive_task_with_expected_name_at(handle, task, expected, instant),
                        protocolOnMalformed: true)
                }
            }
        }
    }

    func unarchiveTask(taskID: String, occurredAt: String) throws -> TaskCommandResult {
        try taskID.withCString { task in
            try occurredAt.withCString { instant in
                try decode(tt_bridge_unarchive_task_at(handle, task, instant), protocolOnMalformed: true)
            }
        }
    }

    func startTracking(taskID: String, expectedActiveID: String?, occurredAt: String) throws -> TrackingCommandResult {
        try taskID.withCString { task in
            try occurredAt.withCString { instant in
                try withOptionalCString(expectedActiveID) { active in
                    try decode(tt_bridge_start_tracking_if_active_at(handle, task, active, instant))
                }
            }
        }
    }

    func stopTracking(worklogID: String, occurredAt: String) throws -> TrackingCommandResult {
        try worklogID.withCString { worklog in
            try occurredAt.withCString { instant in
                try decode(tt_bridge_stop_tracking_at(handle, worklog, instant))
            }
        }
    }

    func pauseTracking(worklogID: String, occurredAt: String) throws -> TrackingPauseResult {
        try worklogID.withCString { worklog in
            try occurredAt.withCString { instant in
                try decode(tt_bridge_pause_tracking_at(handle, worklog, instant))
            }
        }
    }

    func resumeTracking(taskID: String, occurredAt: String) throws -> TrackingCommandResult {
        try taskID.withCString { task in
            try occurredAt.withCString { instant in
                try decode(tt_bridge_resume_tracking_at(handle, task, instant))
            }
        }
    }

    private func withOptionalCString<Value>(_ value: String?, _ operation: (UnsafePointer<CChar>?) throws -> Value)
        rethrows -> Value
    {
        if let value { return try value.withCString { try operation($0) } }
        return try operation(nil)
    }

    func closeWorklogGaps(worklog: WorklogItem, start: String?, end: String?) throws -> WorklogGapTimes {
        try worklog.id.withCString { id in
            try worklog.taskId.withCString { task in
                try withOptionalCString(start) { start in
                    try withOptionalCString(end) { end in
                        try decode(tt_bridge_close_worklog_gaps(handle, id, task, start, end))
                    }
                }
            }
        }
    }

    func correctWorklog(
        expected: WorklogItem, replacementStart: String,
        replacementEnd: String?, occurredAt: String
    ) throws -> WorklogCorrectionResult {
        try expected.id.withCString { worklog in
            try expected.start.withCString { originalStart in
                try withOptionalCString(expected.end) { originalEnd in
                    try replacementStart.withCString { start in
                        try withOptionalCString(replacementEnd) { end in
                            try occurredAt.withCString { instant in
                                try decode(
                                    tt_bridge_correct_worklog_at(
                                        handle, worklog, originalStart, originalEnd,
                                        start, end, instant), protocolOnMalformed: true)
                            }
                        }
                    }
                }
            }
        }
    }

    func history(taskID: String, cursor: String?) throws -> HistoryPage {
        try taskID.withCString { task in
            try withOptionalCString(cursor) { try decode(tt_bridge_history(handle, task, $0)) }
        }
    }

    func dayOverview(timeZone: String, now: String) throws -> DayOverview {
        try timeZone.withCString { timeZone in
            try now.withCString { now in try decode(tt_bridge_day_overview(handle, timeZone, now)) }
        }
    }

    func searchTasks(query: String, project: SearchedProject) throws -> [String] {
        guard !query.utf8.contains(0) else {
            throw BridgeFailure(message: "Task search queries must not contain null characters.")
        }
        let projectID: String? =
            switch project {
            case .any: nil
            case .withoutProject: ""
            case .project(let id): id
            }
        return try query.withCString { query in
            try withOptionalCString(projectID) { try decode(tt_bridge_search_tasks(handle, query, $0)) }
        }
    }

    func moveCandidates(sourceTaskID: String, query: String) throws -> [String] {
        guard !query.utf8.contains(0) else {
            throw BridgeFailure(message: "Move search queries must not contain null characters.")
        }
        nonisolated struct Candidate: Decodable { let id: String }
        let candidates: [Candidate] = try sourceTaskID.withCString { source in
            try query.withCString { query in
                try decode(tt_bridge_move_candidates_with_projects(handle, source, query))
            }
        }
        return candidates.map(\.id)
    }

    func moveWorklog(expected: WorklogItem, destinationTaskID: String) throws -> WorklogMoveResult {
        try expected.id.withCString { worklog in
            try expected.taskId.withCString { source in
                try expected.start.withCString { start in
                    try withOptionalCString(expected.end) { end in
                        try destinationTaskID.withCString { destination in
                            try decode(
                                tt_bridge_move_worklog(handle, worklog, source, start, end, destination),
                                protocolOnMalformed: true)
                        }
                    }
                }
            }
        }
    }

    func splitWorklog(expected: WorklogItem, splitAt: String, move: WorklogSplitMove?, occurredAt: String) throws
        -> WorklogSplitResult
    {
        try expected.id.withCString { worklog in
            try expected.taskId.withCString { task in
                try expected.start.withCString { start in
                    try withOptionalCString(expected.end) { end in
                        try splitAt.withCString { split in
                            try withOptionalCString(move?.half.rawValue) { half in
                                try withOptionalCString(move?.destinationTaskID) { destination in
                                    try occurredAt.withCString { instant in
                                        try decode(
                                            tt_bridge_split_worklog_at(
                                                handle, worklog, task, start, end, split, half, destination,
                                                instant), protocolOnMalformed: true)
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    func deleteWorklog(expected: WorklogItem) throws -> WorklogDeletionResult {
        guard let expectedEnd = expected.end else {
            throw BridgeFailure(message: "Running worklogs cannot be deleted. Stop the timer first.")
        }
        return try expected.id.withCString { worklog in
            try expected.taskId.withCString { task in
                try expected.start.withCString { start in
                    try expectedEnd.withCString { end in
                        try decode(
                            tt_bridge_delete_worklog(handle, worklog, task, start, end),
                            protocolOnMalformed: true)
                    }
                }
            }
        }
    }
}

/// Runs every handle operation, including opening and closing, one at a time and in order on its own queue: the Rust
/// handle is not thread-safe, and the calls block. The queue is the actor's executor, so the compiler checks that the
/// handle never leaves it.
actor TrackerWorker: TrackerClient, ReportClient {
    private let queue = DispatchSerialQueue(label: "com.timetracker.connection", qos: .utility)
    private let localDatabasePath: String?
    private var bridge: RustBridge?

    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    init(localDatabasePath: String? = nil) { self.localDatabasePath = localDatabasePath }

    // Isolated, so the handle closes on the queue wherever the last reference goes away.
    isolated deinit { bridge?.close() }

    private func currentBridge() throws -> RustBridge {
        guard let bridge else { throw BridgeFailure(message: "No tracker connection is open.") }
        return bridge
    }

    private func ensureBridge(_ settings: ConnectionSettings) throws -> RustBridge {
        if let bridge { return bridge }
        let opened = try RustBridge(settings: settings, localDatabasePath: localDatabasePath)
        bridge = opened
        return opened
    }

    func openConfigured(_ settings: ConnectionSettings) throws -> TaskListResources {
        // Keep a saved server handle when its first refresh fails. Never fall back to SQLite.
        bridge = try RustBridge(settings: settings, localDatabasePath: localDatabasePath)
        return try currentBridge().refreshTaskList()
    }

    func test(_ settings: ConnectionSettings) throws {
        let candidate = try RustBridge(settings: settings, localDatabasePath: localDatabasePath)
        try candidate.testConnection()
    }

    func connect(_ settings: ConnectionSettings) throws -> TaskListResources {
        let candidate = try RustBridge(settings: settings, localDatabasePath: localDatabasePath)
        let resources = try candidate.refreshTaskList()
        bridge = candidate
        return resources
    }

    func refreshTaskList(settings: ConnectionSettings) throws -> TaskListResources {
        try ensureBridge(settings).refreshTaskList()
    }

    func createTask(name: String, projectID: String?, occurredAt: String) throws -> TaskCreationResult {
        try currentBridge().createTask(name: name, projectID: projectID, occurredAt: occurredAt)
    }

    func createProject(name: String, occurredAt: String) throws -> ProjectCommandResult {
        try currentBridge().createProject(name: name, occurredAt: occurredAt)
    }

    func renameProject(projectID: String, expectedName: String, name: String, occurredAt: String) throws
        -> ProjectCommandResult
    {
        try currentBridge().renameProject(
            projectID: projectID, expectedName: expectedName, name: name, occurredAt: occurredAt)
    }

    func moveTask(taskID: String, expectedProjectID: String?, projectID: String?, occurredAt: String) throws
        -> TaskCommandResult
    {
        try currentBridge().moveTask(
            taskID: taskID, expectedProjectID: expectedProjectID, projectID: projectID, occurredAt: occurredAt)
    }

    func renameTask(taskID: String, expectedName: String, name: String, occurredAt: String) throws
        -> TaskCommandResult
    {
        try currentBridge().renameTask(
            taskID: taskID, expectedName: expectedName, name: name, occurredAt: occurredAt)
    }

    func previewInactiveTasks(inactiveDays: Int, asOf: String) throws -> InactiveTaskPreview {
        try currentBridge().previewInactiveTasks(inactiveDays: inactiveDays, asOf: asOf)
    }

    func archiveInactiveTasks(preview: InactiveTaskPreview) throws -> InactiveTaskArchiveResult {
        try currentBridge().archiveInactiveTasks(preview: preview)
    }

    func archiveTask(taskID: String, expectedName: String, occurredAt: String) throws -> TaskCommandResult {
        try currentBridge().archiveTask(taskID: taskID, expectedName: expectedName, occurredAt: occurredAt)
    }

    func unarchiveTask(taskID: String, occurredAt: String) throws -> TaskCommandResult {
        try currentBridge().unarchiveTask(taskID: taskID, occurredAt: occurredAt)
    }

    func refreshTaskListWithTotals(settings: ConnectionSettings, start: String, end: String, now: String)
        throws -> TaskListTotalsRefresh
    {
        try ensureBridge(settings).refreshTaskListWithTotals(start: start, end: end, now: now)
    }

    func startTracking(taskID: String, expectedActiveID: String?, occurredAt: String) throws
        -> TrackingCommandResult
    {
        try currentBridge().startTracking(
            taskID: taskID, expectedActiveID: expectedActiveID, occurredAt: occurredAt)
    }

    func stopTracking(worklogID: String, occurredAt: String) throws -> TrackingCommandResult {
        try currentBridge().stopTracking(worklogID: worklogID, occurredAt: occurredAt)
    }

    func pauseTracking(worklogID: String, occurredAt: String) throws -> TrackingPauseResult {
        try currentBridge().pauseTracking(worklogID: worklogID, occurredAt: occurredAt)
    }

    func resumeTracking(taskID: String, occurredAt: String) throws -> TrackingCommandResult {
        try currentBridge().resumeTracking(taskID: taskID, occurredAt: occurredAt)
    }

    func closeWorklogGaps(worklog: WorklogItem, start: String?, end: String?) throws -> WorklogGapTimes {
        try currentBridge().closeWorklogGaps(worklog: worklog, start: start, end: end)
    }

    func correctWorklog(
        expected: WorklogItem, replacementStart: String,
        replacementEnd: String?, occurredAt: String
    ) throws -> WorklogCorrectionResult {
        try currentBridge().correctWorklog(
            expected: expected, replacementStart: replacementStart,
            replacementEnd: replacementEnd, occurredAt: occurredAt)
    }

    func history(taskID: String, cursor: String?) throws -> HistoryPage {
        try currentBridge().history(taskID: taskID, cursor: cursor)
    }

    func dayOverview(timeZone: String, now: String) throws -> DayOverview {
        try currentBridge().dayOverview(timeZone: timeZone, now: now)
    }

    func searchTasks(query: String, project: SearchedProject) throws -> [String] {
        try currentBridge().searchTasks(query: query, project: project)
    }

    func moveCandidates(sourceTaskID: String, query: String) throws -> [String] {
        try currentBridge().moveCandidates(sourceTaskID: sourceTaskID, query: query)
    }

    func moveWorklog(expected: WorklogItem, destinationTaskID: String) throws -> WorklogMoveResult {
        try currentBridge().moveWorklog(expected: expected, destinationTaskID: destinationTaskID)
    }

    func splitWorklog(expected: WorklogItem, splitAt: String, move: WorklogSplitMove?, occurredAt: String) throws
        -> WorklogSplitResult
    {
        try currentBridge().splitWorklog(
            expected: expected, splitAt: splitAt, move: move, occurredAt: occurredAt)
    }

    func deleteWorklog(expected: WorklogItem) throws -> WorklogDeletionResult {
        try currentBridge().deleteWorklog(expected: expected)
    }
}
