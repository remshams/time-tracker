import Foundation
import XCTest
@testable import TrackerClient

struct TestTimeout: Error, CustomStringConvertible {
    let description: String
}

// Conforms in an extension, because the methods in a declaration that names a nonisolated protocol lose the main actor.
extension FakeClient: TrackerClient, ReportClient {}

@MainActor
final class FakeClient {
    enum Operation: Equatable {
        case open(ConnectionSettings)
        case test(ConnectionSettings)
        case connect(ConnectionSettings)
        case refresh(ConnectionSettings)
        case create(name: String, project: String? = nil, at: String)
        case createProject(name: String, at: String)
        case renameProject(project: String, expectedName: String, name: String, at: String)
        case moveTask(task: String, expectedProject: String?, project: String?, at: String)
        case inactivePreview(days: Int, at: String)
        case archiveInactive(InactiveTaskPreview)
        case archive(task: String, expectedName: String, at: String)
        case unarchive(task: String, at: String)
        case rename(task: String, expectedName: String, name: String, at: String)
        case correct(expected: WorklogItem, start: String, end: String?, at: String)
        case search(query: String, project: SearchedProject = .any)
        case candidates(source: String, query: String)
        case move(expected: WorklogItem, destination: String)
        case split(expected: WorklogItem, at: String, move: WorklogSplitMove?, occurredAt: String)
        case delete(expected: WorklogItem)
        case start(task: String, expected: String?, at: String)
        case stop(worklog: String, at: String)
        case pause(worklog: String, at: String)
        case resume(task: String, at: String)
        case history(task: String, cursor: String?)
        case dayOverview(timeZone: String, now: String)
        case report(settings: ConnectionSettings, start: String, end: String, now: String)
    }

    enum Reply {
        case taskList(TaskListResources)
        case history(HistoryPage)
        case dayOverview(DayOverview)
        case tested
        case inactivePreview(InactiveTaskPreview)
        case archivedInactive(InactiveTaskArchiveResult)
        case created(TaskCreationResult)
        case project(ProjectCommandResult)
        case corrected(WorklogCorrectionResult)
        case found([String])
        case moved(WorklogMoveResult)
        case divided(WorklogSplitResult)
        case deleted(WorklogDeletionResult)
        case paused(TrackingPauseResult)
        case report(TaskListTotalsRefresh)
        case task(TaskCommandResult)
        case tracking(TrackingCommandResult)
    }

    @MainActor
    struct Request {
        let operation: Operation
        let complete: (Result<Reply, Error>) -> Void
        let publishAfterCommand: (TaskListResources) -> Void

        func succeed(_ resources: TaskListResources, applyingTaskCommand: Bool = false, stopped: WorklogItem? = nil) {
            switch operation {
            case .rename(let id, _, _, _), .archive(let id, _, _), .unarchive(let id, _):
                var task =
                    resources.tasks.first { $0.id == id }
                    ?? TaskItem(id: "", name: "Missing task", archived: false, latestStart: nil)
                let (desiredName, desiredArchived) = requestedTaskValues
                if applyingTaskCommand {
                    task = TaskItem(
                        id: id, name: desiredName ?? task.name,
                        archived: desiredArchived ?? task.archived, latestStart: task.latestStart)
                }
                if task.id == id, desiredName.map({ $0 == task.name }) ?? true,
                    desiredArchived.map({ $0 == task.archived }) ?? true
                {
                    publishAfterCommand(resources)
                }
                complete(.success(.task(TaskCommandResult(task: task))))
            case .start, .stop, .resume:
                publishAfterCommand(resources)
                complete(.success(.tracking(TrackingCommandResult(active: resources.active, stopped: stopped))))
            default: complete(.success(.taskList(resources)))
            }
        }
        /// The name and archived state that a task command asks for, or nil for a value it leaves alone.
        private var requestedTaskValues: (name: String?, archived: Bool?) {
            switch operation {
            case .rename(_, _, let name, _): (TaskNameEditingPolicy.normalized(name), nil)
            case .archive: (nil, true)
            case .unarchive: (nil, false)
            default: (nil, nil)
            }
        }
        func succeed(_ page: HistoryPage) { complete(.success(.history(page))) }
        func succeed(_ overview: DayOverview) { complete(.success(.dayOverview(overview))) }
        func succeed(_ report: TaskListTotalsRefresh) { complete(.success(.report(report))) }
        func paused(_ resources: TaskListResources, didStop: Bool = true, stopped: WorklogItem? = nil) {
            publishAfterCommand(resources)
            complete(
                .success(.paused(TrackingPauseResult(active: resources.active, stopped: stopped, didStop: didStop))))
        }
        func created(task: TaskItem) {
            complete(.success(.created(TaskCreationResult(task: task))))
        }
        func saved(project: ProjectItem) {
            complete(.success(.project(ProjectCommandResult(project: project))))
        }
        func saved(task: TaskItem) {
            complete(.success(.task(TaskCommandResult(task: task))))
        }
        func created(taskID: String, resources: TaskListResources) {
            let task =
                resources.tasks.first { $0.id == taskID }
                ?? TaskItem(id: "", name: "Missing task", archived: false, latestStart: nil)
            if !task.id.isEmpty { publishAfterCommand(resources) }
            complete(.success(.created(TaskCreationResult(task: task))))
        }
        func corrected(worklog: WorklogItem, resources: TaskListResources) {
            if case .correct(let expected, let start, let end, _) = operation,
                worklog.id == expected.id, worklog.taskId == expected.taskId,
                sameWorklogTimestamp(worklog.start, start), sameWorklogTimestamp(worklog.end, end)
            {
                publishAfterCommand(resources)
            }
            complete(.success(.corrected(WorklogCorrectionResult(worklog: worklog))))
        }
        func found(_ taskIDs: [String]) { complete(.success(.found(taskIDs))) }
        func moved(worklog: WorklogItem) {
            complete(.success(.moved(WorklogMoveResult(worklog: worklog))))
        }
        func moved(worklog: WorklogItem, resources: TaskListResources) {
            if case .move(let expected, let destination) = operation,
                worklog.id == expected.id, worklog.taskId == destination,
                sameWorklogTimestamp(worklog.start, expected.start), sameWorklogTimestamp(worklog.end, expected.end)
            {
                publishAfterCommand(resources)
            }
            complete(.success(.moved(WorklogMoveResult(worklog: worklog))))
        }
        func divided(_ result: WorklogSplitResult, resources: TaskListResources) {
            publishAfterCommand(resources)
            complete(.success(.divided(result)))
        }
        func deleted(worklog: WorklogItem) {
            complete(.success(.deleted(WorklogDeletionResult(worklog: worklog))))
        }
        func deleted(worklog: WorklogItem, resources: TaskListResources) {
            if case .delete(let expected) = operation, worklog == expected { publishAfterCommand(resources) }
            complete(.success(.deleted(WorklogDeletionResult(worklog: worklog))))
        }
        func inactivePreview(_ preview: InactiveTaskPreview) { complete(.success(.inactivePreview(preview))) }
        func archivedInactive(count: Int, resources: TaskListResources) {
            if count >= 0 { publishAfterCommand(resources) }
            complete(.success(.archivedInactive(InactiveTaskArchiveResult(archivedCount: count))))
        }
        func tested() { complete(.success(.tested)) }
        func fail(_ error: Error) { complete(.failure(error)) }
    }

    private var requests: [Request] = []
    private var deliveringReplies = 0
    private var closed = false
    var hasPendingRequests: Bool { !outstanding.isEmpty || deliveringReplies > 0 }
    /// Whether a request has its reply but the code that sent the request hasn't resumed yet.
    var hasReplyInFlight: Bool { deliveringReplies > outstanding.count }
    private var commandPublication: TaskListResources?
    private var waiters: [(id: UUID, expectation: XCTestExpectation)] = []
    private var outstanding: [UUID: CheckedContinuation<Reply, Error>] = [:]
    private(set) var operations: [Operation] = []
    private(set) var maximumOutstandingRequests = 0

    func next(timeout: TimeInterval = 0.5, file: StaticString = #filePath, line: UInt = #line) async throws -> Request {
        if !requests.isEmpty { return requests.removeFirst() }
        let description =
            "Next client request after \(operations.last.map { String(describing: $0) } ?? "startup") at \(file):\(line)"
        let expectation = XCTestExpectation(description: description)
        let id = UUID()
        waiters.append((id, expectation))
        let result = await XCTWaiter.fulfillment(of: [expectation], timeout: timeout)
        waiters.removeAll { $0.id == id }
        guard result == .completed, !requests.isEmpty else {
            cancelOutstanding()
            throw TestTimeout(description: "Timed out waiting for \(description)")
        }
        return requests.removeFirst()
    }

    func cancelOutstanding() {
        let continuations = outstanding.values
        outstanding.removeAll()
        requests.removeAll()
        let expectations = waiters.map(\.expectation)
        waiters.removeAll()
        for expectation in expectations { expectation.fulfill() }
        for continuation in continuations {
            continuation.resume(throwing: CancellationError())
        }
    }

    func close() {
        closed = true
        commandPublication = nil
        cancelOutstanding()
    }

    private func perform(_ operation: Operation) async throws -> Reply {
        guard !closed else { throw CancellationError() }
        deliveringReplies += 1
        operations.append(operation)
        defer { deliveringReplies -= 1 }
        return try await withCheckedThrowingContinuation { continuation in
            let id = UUID()
            outstanding[id] = continuation
            maximumOutstandingRequests = max(maximumOutstandingRequests, outstanding.count)
            let request = Request(
                operation: operation,
                complete: { [weak self] result in
                    guard let self, let continuation = outstanding.removeValue(forKey: id) else { return }
                    continuation.resume(with: result)
                },
                publishAfterCommand: { [weak self] resources in
                    guard let self, !closed else { return }
                    commandPublication = resources
                })
            requests.append(request)
            if !waiters.isEmpty { waiters.removeFirst().expectation.fulfill() }
        }
    }

    private func wrongReply(_ expected: String, operation: Operation) -> TestTimeout {
        let message = "Expected a \(expected) reply for \(operation)."
        XCTFail(message)
        return TestTimeout(description: message)
    }

    private func taskListReply(_ operation: Operation) async throws -> TaskListResources {
        guard case .taskList(let value) = try await perform(operation) else {
            throw wrongReply("resources", operation: operation)
        }
        return value
    }

    private func taskReply(_ operation: Operation) async throws -> TaskCommandResult {
        guard case .task(let value) = try await perform(operation) else {
            throw wrongReply("task command", operation: operation)
        }
        return value
    }

    private func trackingReply(_ operation: Operation) async throws -> TrackingCommandResult {
        guard case .tracking(let value) = try await perform(operation) else {
            throw wrongReply("tracking command", operation: operation)
        }
        return value
    }

    func openConfigured(_ settings: ConnectionSettings) async throws -> TaskListResources {
        try await taskListReply(.open(settings))
    }
    func test(_ settings: ConnectionSettings) async throws { _ = try await perform(.test(settings)) }
    func connect(_ settings: ConnectionSettings) async throws -> TaskListResources {
        try await taskListReply(.connect(settings))
    }
    func refreshTaskList(settings: ConnectionSettings) async throws -> TaskListResources {

        if let resources = commandPublication {
            commandPublication = nil
            operations.append(.refresh(settings))
            return resources
        }
        return try await taskListReply(.refresh(settings))
    }
    func startTracking(taskID: String, expectedActiveID: String?, occurredAt: String) async throws
        -> TrackingCommandResult
    {
        try await trackingReply(.start(task: taskID, expected: expectedActiveID, at: occurredAt))
    }
    func stopTracking(worklogID: String, occurredAt: String) async throws -> TrackingCommandResult {
        try await trackingReply(.stop(worklog: worklogID, at: occurredAt))
    }
    func pauseTracking(worklogID: String, occurredAt: String) async throws -> TrackingPauseResult {
        guard case .paused(let value) = try await perform(.pause(worklog: worklogID, at: occurredAt)) else {
            throw wrongReply("pause", operation: .pause(worklog: worklogID, at: occurredAt))
        }
        return value
    }
    func resumeTracking(taskID: String, occurredAt: String) async throws -> TrackingCommandResult {
        try await trackingReply(.resume(task: taskID, at: occurredAt))
    }
    func createTask(name: String, projectID: String?, occurredAt: String) async throws -> TaskCreationResult {
        let operation = Operation.create(name: name, project: projectID, at: occurredAt)
        guard case .created(let value) = try await perform(operation) else {
            throw wrongReply("creation", operation: operation)
        }
        return value
    }
    func createProject(name: String, occurredAt: String) async throws -> ProjectCommandResult {
        let operation = Operation.createProject(name: name, at: occurredAt)
        guard case .project(let value) = try await perform(operation) else {
            throw wrongReply("project creation", operation: operation)
        }
        return value
    }
    func renameProject(projectID: String, expectedName: String, name: String, occurredAt: String) async throws
        -> ProjectCommandResult
    {
        let operation = Operation.renameProject(
            project: projectID, expectedName: expectedName, name: name, at: occurredAt)
        guard case .project(let value) = try await perform(operation) else {
            throw wrongReply("project rename", operation: operation)
        }
        return value
    }
    func moveTask(taskID: String, expectedProjectID: String?, projectID: String?, occurredAt: String) async throws
        -> TaskCommandResult
    {
        try await taskReply(
            .moveTask(task: taskID, expectedProject: expectedProjectID, project: projectID, at: occurredAt))
    }
    func previewInactiveTasks(inactiveDays: Int, asOf: String) async throws -> InactiveTaskPreview {
        let operation = Operation.inactivePreview(days: inactiveDays, at: asOf)
        guard case .inactivePreview(let value) = try await perform(operation) else {
            throw wrongReply("inactive preview", operation: operation)
        }
        return value
    }
    func archiveInactiveTasks(preview: InactiveTaskPreview) async throws -> InactiveTaskArchiveResult {
        let operation = Operation.archiveInactive(preview)
        guard case .archivedInactive(let value) = try await perform(operation) else {
            throw wrongReply("inactive archive", operation: operation)
        }
        return value
    }
    func archiveTask(taskID: String, expectedName: String, occurredAt: String) async throws -> TaskCommandResult {
        try await taskReply(.archive(task: taskID, expectedName: expectedName, at: occurredAt))
    }
    func unarchiveTask(taskID: String, occurredAt: String) async throws -> TaskCommandResult {
        try await taskReply(.unarchive(task: taskID, at: occurredAt))
    }
    func renameTask(taskID: String, expectedName: String, name: String, occurredAt: String) async throws
        -> TaskCommandResult
    {
        try await taskReply(.rename(task: taskID, expectedName: expectedName, name: name, at: occurredAt))
    }
    /// The answer to `closeWorklogGaps`. No neighboring worklog lies in the chosen minutes unless a test sets one.
    var gapAnswer: (_ start: String?, _ end: String?) throws -> WorklogGapTimes = {
        WorklogGapTimes(start: $0, end: $1)
    }
    /// Not an operation: it answers at once.
    func closeWorklogGaps(worklog: WorklogItem, start: String?, end: String?) async throws -> WorklogGapTimes {
        try gapAnswer(start, end)
    }
    func correctWorklog(
        expected: WorklogItem, replacementStart: String, replacementEnd: String?,
        occurredAt: String
    ) async throws -> WorklogCorrectionResult {
        let operation = Operation.correct(
            expected: expected, start: replacementStart, end: replacementEnd, at: occurredAt)
        guard case .corrected(let value) = try await perform(operation) else {
            throw wrongReply("correction", operation: operation)
        }
        return value
    }
    func searchTasks(query: String, project: SearchedProject) async throws -> [String] {
        let operation = Operation.search(query: query, project: project)
        guard case .found(let value) = try await perform(operation) else {
            throw wrongReply("search", operation: operation)
        }
        return value
    }
    func moveCandidates(sourceTaskID: String, query: String) async throws -> [String] {
        let operation = Operation.candidates(source: sourceTaskID, query: query)
        guard case .found(let value) = try await perform(operation) else {
            throw wrongReply("candidates", operation: operation)
        }
        return value
    }
    func moveWorklog(expected: WorklogItem, destinationTaskID: String) async throws -> WorklogMoveResult {
        let operation = Operation.move(expected: expected, destination: destinationTaskID)
        guard case .moved(let value) = try await perform(operation) else {
            throw wrongReply("move", operation: operation)
        }
        return value
    }
    func splitWorklog(expected: WorklogItem, splitAt: String, move: WorklogSplitMove?, occurredAt: String) async throws
        -> WorklogSplitResult
    {
        let operation = Operation.split(expected: expected, at: splitAt, move: move, occurredAt: occurredAt)
        guard case .divided(let value) = try await perform(operation) else {
            throw wrongReply("split", operation: operation)
        }
        return value
    }
    func deleteWorklog(expected: WorklogItem) async throws -> WorklogDeletionResult {
        let operation = Operation.delete(expected: expected)
        guard case .deleted(let value) = try await perform(operation) else {
            throw wrongReply("deletion", operation: operation)
        }
        return value
    }
    func history(taskID: String, cursor: String?) async throws -> HistoryPage {
        guard case .history(let value) = try await perform(.history(task: taskID, cursor: cursor)) else {
            throw wrongReply("history", operation: .history(task: taskID, cursor: cursor))
        }
        return value
    }
    func dayOverview(timeZone: String, now: String) async throws -> DayOverview {
        let operation = Operation.dayOverview(timeZone: timeZone, now: now)
        guard case .dayOverview(let value) = try await perform(operation) else {
            throw wrongReply("day overview", operation: operation)
        }
        return value
    }
    func refreshTaskListWithTotals(settings: ConnectionSettings, start: String, end: String, now: String)
        async throws -> TaskListTotalsRefresh
    {
        let operation = Operation.report(settings: settings, start: start, end: end, now: now)
        guard case .report(let value) = try await perform(operation) else {
            throw wrongReply("task list totals", operation: operation)
        }
        return value
    }

}

@MainActor
final class FakeClock: TrackerClock {
    var now = Date(timeIntervalSince1970: 1_735_689_600)
    var uptime: TimeInterval = 100
}

final class ScheduledAction: TrackerCancellation {
    let delay: TimeInterval
    let repeating: Bool
    let tolerance: TimeInterval
    private let action: @MainActor () -> Void
    private(set) var cancelled = false

    init(delay: TimeInterval, repeating: Bool, tolerance: TimeInterval, action: @escaping @MainActor () -> Void) {
        self.delay = delay
        self.repeating = repeating
        self.tolerance = tolerance
        self.action = action
    }
    func cancel() { cancelled = true }
    @MainActor func fire() {
        guard !cancelled else { return }
        if !repeating { cancelled = true }
        action()
    }
}

@MainActor
final class FakeScheduler: TrackerScheduler {
    private(set) var scheduled: [ScheduledAction] = []
    var active: [ScheduledAction] { scheduled.filter { !$0.cancelled } }
    var poll: ScheduledAction? { active.last { !$0.repeating && $0.tolerance > 0 } }
    var display: ScheduledAction? { active.last { $0.repeating && $0.delay == 1 } }
    var menuBarClock: ScheduledAction? { active.last { $0.repeating && $0.delay == 60 } }

    func schedule(
        after delay: TimeInterval, repeating: Bool, tolerance: TimeInterval,
        action: @escaping @MainActor () -> Void
    ) -> any TrackerCancellation {
        let token = ScheduledAction(delay: delay, repeating: repeating, tolerance: tolerance, action: action)
        scheduled.append(token)
        return token
    }
}

@MainActor
final class MemorySettings: ConnectionSettingsRepository {
    var saved: ConnectionSettings?
    private(set) var writes: [ConnectionSettings] = []
    init(_ saved: ConnectionSettings? = nil) { self.saved = saved }
    func load() -> ConnectionSettings? { saved }
    func save(_ settings: ConnectionSettings) { saved = settings; writes.append(settings) }
}

@MainActor
extension TrackingStore {
    /// Builds the store for tests of its state, which send no tracking request.
    convenience init(clock: FakeClock = FakeClock()) {
        let catalog = TaskCatalogStore()
        self.init(
            client: FakeClient(), clock: clock, connection: ConnectionStore(settings: .local), catalog: catalog,
            groups: TaskGroupStore(catalog: catalog, projects: ProjectStore(client: FakeClient())),
            gate: PresentationGate(),
            displayClock: DisplayClock(scheduler: FakeScheduler()))
    }
}

/// Answers the worklog rules with canned JSON in the Rust core's format and records each request.
///
/// The rules themselves are tested in Rust, so these answers only exercise how the package sends requests and shows
/// answers. Without a set answer, the days are empty, the correction preview accepts the draft as sent and there are no
/// switch times.
@MainActor
final class FakeWorklogRules: WorklogRules {
    var daysAnswer = #"{"data":{"days":[],"axis":{"startHour":9,"endHour":17}}}"#
    var previewAnswer: (@MainActor (WorklogCorrectionPreviewRequest) -> String)?
    private(set) var dayRequests: [WorklogDaysRequest] = []
    private(set) var previewRequests: [WorklogCorrectionPreviewRequest] = []
    /// Without a set answer, the tasks add up as in the core, whose tests cover the sums.
    var projectTotalsAnswer: String?
    var switchTimesAnswer: (@MainActor (SwitchTimesRequest) -> String)?
    /// Without a set answer, no text can be read, so it is all task name.
    var taskQueryAnswer: (@MainActor (TaskQueryRequest) -> TaskQueryAnswer)?
    private(set) var switchTimesRequests: [SwitchTimesRequest] = []

    func worklogDays(_ request: String) -> String {
        guard let decoded = try? JSONDecoder().decode(WorklogDaysRequest.self, from: Data(request.utf8)) else {
            return Self.unreadable
        }
        dayRequests.append(decoded)
        return daysAnswer
    }

    func projectTotals(_ request: String) -> String {
        guard let decoded = try? JSONDecoder().decode(ProjectTotalsRequest.self, from: Data(request.utf8)) else {
            return Self.unreadable
        }
        if let projectTotalsAnswer { return projectTotalsAnswer }
        let sums = Dictionary(grouping: decoded.tasks, by: \.projectId).mapValues {
            $0.reduce(0) { $0 + $1.durationMicroseconds }
        }
        let totals = sums.sorted { ($1.key == nil ? 1 : 0, $0.value) > ($0.key == nil ? 1 : 0, $1.value) }.map {
            ProjectTotalsRequest.Entry(projectId: $0.key, durationMicroseconds: $0.value)
        }
        guard let answer = try? JSONEncoder().encode(ProjectTotalsAnswer(totals: totals)) else {
            return Self.unreadable
        }
        return #"{"data":\#(String(decoding: answer, as: UTF8.self))}"#
    }

    func readTaskQuery(_ request: String) -> String {
        guard let decoded = try? JSONDecoder().decode(TaskQueryRequest.self, from: Data(request.utf8)),
            let taskQueryAnswer
        else { return Self.unreadable }
        return Self.answer(taskQueryAnswer(decoded))
    }

    func previewWorklogCorrection(_ request: String) -> String {
        guard
            let decoded = try? JSONDecoder().decode(WorklogCorrectionPreviewRequest.self, from: Data(request.utf8))
        else { return Self.unreadable }
        previewRequests.append(decoded)
        if let previewAnswer { return previewAnswer(decoded) }
        let start = decoded.start?.at ?? decoded.originalStart
        let end = decoded.end?.at ?? decoded.originalEnd
        let preview = WorklogCorrectionPreview(
            start: start, end: end,
            durationSeconds: end.flatMap(parseTimestamp).map { Int($0.timeIntervalSince(parseTimestamp(start)!)) },
            problem: nil, message: nil)
        return Self.answer(preview)
    }

    func switchTimes(_ request: String) -> String {
        guard let decoded = try? JSONDecoder().decode(SwitchTimesRequest.self, from: Data(request.utf8)) else {
            return Self.unreadable
        }
        switchTimesRequests.append(decoded)
        if let switchTimesAnswer { return switchTimesAnswer(decoded) }
        return Self.answer(
            SwitchTimes(suggestions: [], preselected: nil, typedAt: nil, message: nil))
    }

    /// `value` as the bridge's `{"data": ...}` answer.
    static func answer(_ value: some Encodable) -> String {
        guard let data = try? JSONEncoder().encode(value) else { return unreadable }
        return "{\"data\":\(String(decoding: data, as: UTF8.self))}"
    }

    /// The answer to a request the fake can't read, as the bridge answers a malformed one.
    private static let unreadable = #"{"error":"Invalid request","kind":"general"}"#
}

@MainActor
final class Fixture {
    let client = FakeClient()
    let rules = FakeWorklogRules()
    let clock = FakeClock()
    let scheduler = FakeScheduler()
    let settings: MemorySettings
    let features: TrackerFeatures
    var sync: TrackerSync { features.sync }
    var trackingAvailability: TrackingAvailability { features.trackingAvailability }
    var trackingAutomation: TrackingAutomationStore { features.trackingAutomation }
    var taskRename: TaskRenameStore { features.taskRename }
    var taskArchiving: TaskArchivingStore { features.taskArchiving }
    var taskCreation: TaskCreationStore { features.taskCreation }
    var worklogDeletion: WorklogDeletionStore { features.worklogDeletion }
    var worklogMove: WorklogMoveStore { features.worklogMove }
    var worklogSplit: WorklogSplitStore { features.worklogSplit }
    var bulkTaskArchiving: BulkTaskArchivingStore { features.bulkTaskArchiving }
    var worklogCorrection: WorklogCorrectionStore { features.worklogCorrection }
    var canStartSelectedTask: Bool {
        guard let taskID = features.taskCatalog.selectedTaskID else { return false }
        return trackingAvailability.canStart(taskID: taskID)
    }
    let preferences: MemoryTrackingPreferences
    private let reportsEnabled: Bool

    init(
        saved: ConnectionSettings? = nil, pauseOnScreenLock: Bool = false,
        reports: Bool = false, calendar: Calendar = .autoupdatingCurrent,
        lastTrackedTasks: (any LastTrackedTaskRepository)? = nil,
        taskOrder: (any TaskOrderRepository)? = nil,
        collapsedGroups: (any CollapsedGroupsRepository)? = nil,
        defaultProject: (any DefaultProjectRepository)? = nil,
        switchTimeInterval: (any SwitchTimeIntervalRepository)? = nil
    ) {
        reportsEnabled = reports
        let settings = MemorySettings(saved)
        self.settings = settings
        let preferences = MemoryTrackingPreferences(TrackingPreferences(pauseOnScreenLock: pauseOnScreenLock))
        self.preferences = preferences
        features = TrackerFeatures(
            client: client, rules: rules, clock: clock, scheduler: scheduler, settings: settings,
            trackingPreferences: preferences, lastTrackedTasks: lastTrackedTasks, taskOrder: taskOrder,
            collapsedGroups: collapsedGroups, defaultProject: defaultProject, switchTimeInterval: switchTimeInterval,
            reports: reports ? client : nil, calendar: calendar)
    }

    func cleanup() {
        sync.sleep()
        client.close()
    }

    func start(_ resources: TaskListResources = emptyTaskListResources, rows: [TaskReportTotal] = []) async throws {
        sync.start()
        let open = try await client.next()
        XCTAssertEqual(open.operation, .open(settings.saved ?? .local))
        open.succeed(resources)
        let needsHistory = resources.tasks.contains { !$0.archived }
        for _ in 0..<(Int(needsHistory ? 1 : 0) + Int(reportsEnabled ? 1 : 0)) {
            let request = try await client.next()
            switch request.operation {
            case .history(let taskID, nil):
                XCTAssertEqual(taskID, features.taskCatalog.selectedTaskID)
                request.succeed(emptyPage)
            case .report where reportsEnabled:
                request.succeed(TaskListTotalsRefresh(taskList: resources, rows: rows))
            default:
                XCTFail("Unexpected startup request: \(request.operation)")
                throw TestTimeout(description: "Unexpected startup request.")
            }
        }
        try await settled()
    }

    /// Answers the history's reload of the selected task, which a task list sends when it ends an outage or arrives a
    /// minute after the last load, and settles.
    func settledAfterHistoryReload() async throws {
        let reload = try await client.next()
        XCTAssertEqual(reload.operation, .history(task: features.taskCatalog.selectedTaskID ?? "", cursor: nil))
        reload.succeed(emptyPage)
        try await settled()
    }

    func settled() async throws {
        let finished = Task { @MainActor in
            while (self.client.hasPendingRequests || self.features.worklogHistory.isLoading) && !Task.isCancelled {
                await Task.yield()
            }
        }
        try await taskValue(finished)
    }

    func taskValue<Value, Failure>(
        _ task: Task<Value, Failure>, timeout: TimeInterval = 0.5,
        file: StaticString = #filePath, line: UInt = #line
    ) async throws -> Value {
        let expectation = XCTestExpectation(description: "Asynchronous test task at \(file):\(line)")
        var completedResult: Result<Value, Failure>?
        let observer = Task { @MainActor in
            completedResult = await task.result
            expectation.fulfill()
        }
        let result = await XCTWaiter.fulfillment(of: [expectation], timeout: timeout)
        guard result == .completed, let completedResult else {
            cleanup()
            task.cancel()
            observer.cancel()
            throw TestTimeout(description: "Timed out waiting for asynchronous test task at \(file):\(line)")
        }
        return try completedResult.get()
    }

    /// Moves the clock without a timer tick, so the stores show the new elapsed time only once they refresh.
    func advanceClock(by seconds: TimeInterval) {
        clock.now.addTimeInterval(seconds)
        clock.uptime += seconds
    }

    /// Runs `action`, normally a reply to a request, waits until the app has handled that reply and `condition`
    /// holds, then lets any task the reply started send its first request.
    ///
    /// Waiting for the reply first means a condition that was already true can't end the wait early.
    func update(
        _ description: String, file: StaticString = #filePath, line: UInt = #line,
        after action: () -> Void, until condition: @MainActor () -> Bool = { true }
    ) async throws {
        action()
        try await waitUntil(description, file: file, line: line) {
            !client.hasReplyInFlight && condition()
        }
        await Task.yield()
    }

    /// Waits until the code that sent a request has handled its reply. Call it after a reply that the store must drop,
    /// which leaves no other change to wait for.
    func replyHandled(file: StaticString = #filePath, line: UInt = #line) async throws {
        try await waitUntil("the handled reply", file: file, line: line) { !client.hasReplyInFlight }
    }

    func waitUntil(
        _ description: String, file: StaticString = #filePath, line: UInt = #line,
        _ condition: @MainActor () -> Bool
    ) async throws {
        let deadline = Date().addingTimeInterval(0.5)
        while !condition() {
            guard Date() < deadline else {
                cleanup()
                throw TestTimeout(description: "Timed out waiting for \(description) at \(file):\(line)")
            }
            await Task.yield()
        }
    }
}

let emptyTaskListResources = TaskListResources(tasks: [], active: nil)
let emptyPage = HistoryPage(worklogs: [], nextCursor: nil, reset: false)
let firstTask = TaskItem(id: "task-one", name: "First task", archived: false, latestStart: nil)
let secondTask = TaskItem(id: "task-two", name: "Second task", archived: false, latestStart: nil)
let thirdTask = TaskItem(id: "task-three", name: "Third task", archived: false, latestStart: nil)
let fourthTask = TaskItem(id: "task-four", name: "Fourth task", archived: false, latestStart: nil)
let archivedTask = TaskItem(id: "task-archived", name: "Archived task", archived: true, latestStart: nil)
let activeWorklog = WorklogItem(id: "worklog-active", taskId: "task-one", start: "2024-12-31T23:59:30.000Z", end: nil)
let oldWorklog = WorklogItem(
    id: "worklog-old", taskId: "task-one", start: "2024-12-30T09:00:00.000Z", end: "2024-12-30T10:00:00.000Z")
let serverSettings = ConnectionSettings(mode: .server, serverURL: "https://tracker.example")

@MainActor
func sameWorklogTimestamp(_ lhs: String?, _ rhs: String?) -> Bool {
    if lhs == rhs { return true }
    guard let lhs, let rhs else { return false }
    guard let left = worklogTimestampParts(lhs), let right = worklogTimestampParts(rhs) else { return false }
    return left == right
}

@MainActor
final class MemoryTrackingPreferences: TrackingPreferencesRepository {
    var saved: TrackingPreferences
    private(set) var writes: [TrackingPreferences] = []
    init(_ preferences: TrackingPreferences = TrackingPreferences()) { saved = preferences }
    func load() -> TrackingPreferences { saved }
    func save(_ preferences: TrackingPreferences) { saved = preferences; writes.append(preferences) }
}

final class MemoryCollapsedGroups: CollapsedGroupsRepository {
    private(set) var saved: Set<String>
    private(set) var saves = 0
    init(_ saved: Set<String>) { self.saved = saved }
    func load() -> Set<String> { saved }
    func save(_ groups: Set<String>) {
        saved = groups
        saves += 1
    }
}

final class MemoryDefaultProject: DefaultProjectRepository {
    private(set) var saved: String?
    private(set) var writes: [String?] = []
    init(_ projectID: String? = nil) { saved = projectID }
    func load() -> String? { saved }
    func save(_ projectID: String?) { saved = projectID; writes.append(projectID) }
}

final class MemoryTaskOrder: TaskOrderRepository {
    private(set) var saved: TaskOrder
    private(set) var writes: [TaskOrder] = []
    init(_ order: TaskOrder = .newestFirst) { saved = order }
    func load() -> TaskOrder { saved }
    func save(_ order: TaskOrder) { saved = order; writes.append(order) }
}

extension TaskListResources {
    init(tasks: [TaskItem], active: WorklogItem?) {
        self.init(tasks: tasks, projects: [], active: active)
    }
}

extension TaskListTotalsRefresh {
    init(taskList: TaskListResources, rows: [TaskReportTotal], now: String? = nil) {
        self.init(taskList: taskList, report: TrackerReport(rows: rows, now: now))
    }
}

/// Counts calls to a closure that a store calls, such as a selection or polling closure.
@MainActor
final class CallCount {
    var count = 0
}

extension NavigationStore {
    /// Builds the store for tests that don't look at the sidebar's groups.
    convenience init(catalog: TaskCatalogStore) {
        self.init(
            catalog: catalog, groups: TaskGroupStore(catalog: catalog, projects: ProjectStore(client: FakeClient())))
    }
}

extension [WorklogDestinationGroup] {
    /// The destinations' task IDs in the order the list shows them.
    @MainActor var taskIDs: [String] { flatMap { $0.destinations.map(\.id) } }
}
