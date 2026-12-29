import Foundation

/// The row the Quick Track dialog's arrow keys and Return act on.
public enum QuickTrackHighlight: Equatable, Sendable {
    /// The running task at the top. Return stops it.
    case header
    /// A task in the list. Return starts it.
    case task(String)
    /// The "Create and start" row. Return creates a task named after the search text and starts it.
    case create
}

/// A task row in the Quick Track list.
public struct QuickTrackTask: Identifiable, Equatable, Sendable {
    public let task: TaskItem
    /// The task's time today, or `nil` when it has none.
    public let durationText: DurationLineText?
    public let canStart: Bool
    /// The task's project or "No project", or `nil` while no project exists.
    public let projectName: String?
    /// The project's name when the row is the first of its project in a list grouped by project.
    public let heading: String?
    public var id: String { task.id }
}

/// The Quick Track dialog's top row: the running task or "Not tracking", and today's total. Before the first confirmed
/// task list the app doesn't know whether a task runs, so the row reads the connection status, such as "Unavailable".
public struct QuickTrackHeader: Equatable, Sendable {
    /// The running task's ID, for its color, or `nil` while nothing runs.
    public let taskID: String?
    public let title: String
    /// The running task's project, or `nil` without one.
    public let projectName: String?
    /// The running worklog's time, or `nil` while nothing runs.
    public let elapsedText: DurationLineText?
    public let isRunning: Bool
    /// Whether the tracker can't be reached, so the row shows the outage glyph while nothing runs.
    public let isUnavailable: Bool
    public let canStop: Bool
    public let totalText: DurationLineText
    public let totalsExplanation: String
}

/// What the Quick Track dialog shows, computed from the store values and the latest search result.
public struct QuickTrackContent: Equatable, Sendable {
    public let header: QuickTrackHeader
    /// Connection, stale, auto-pause, tracking and search messages, shown under the search field.
    public let statusLines: [String]
    /// Whether any project exists. Without one, the dialog doesn't mention projects.
    public let hasProjects: Bool
    /// The projects that the text after a `#` can mean, or `nil` when the text has none.
    public let project: QuickTrackProjectChoice?
    /// Whether the tasks stand below headings with their projects, which they do while no task name is typed.
    public let isGrouped: Bool
    public let tasks: [QuickTrackTask]
    /// What the list says while it has no rows and no search runs. Like the sidebar, it names an outage before the first
    /// task list and stays empty while that list loads.
    public let emptyText: String
    /// The name the "Create and start" row creates, or `nil` when the row doesn't show: the search text is blank, or
    /// an active task already has this name, ignoring case. While a create request runs, the row stays even though
    /// the reloaded list already contains the new task, so the highlight doesn't jump to another row before the dialog
    /// closes.
    /// With a picked project, only that project's tasks count.
    public let createName: String?
    /// The project of the task that the "Create and start" row creates. Return creates a new one only after the user
    /// moved to the row.
    public let createProject: QuickTrackProject
    /// Whether the create row can run now. It can't while the state is stale or a create request runs.
    public let canCreate: Bool
    public let highlight: QuickTrackHighlight?
    /// The step that picks when the highlighted task started, or `nil` while the task list shows.
    public let since: QuickTrackSinceContent?

    /// - Parameters:
    ///   - query: the search text. Without a task name, today's tasks come first.
    ///   - results: the task IDs of the latest search, in rank order.
    ///   - highlight: the row the user picked, if any.
    ///   - foundTaskID: the last task that a search left highlighted, if any. It goes before the first match.
    ///   - messages: search and create errors to show under the search field.
    ///   - searchFailed: whether the latest search failed, so `results` doesn't tell which tasks match.
    @MainActor
    init(
        _ inputs: QuickTrackInputs, query: QuickTrackQuery, results: [String], highlight: QuickTrackHighlight?,
        foundTaskID: String? = nil, messages: [String] = [], searchFailed: Bool = false, isCreating: Bool = false,
        since: QuickTrackSinceContent? = nil
    ) {
        self.since = since
        let isRunning = inputs.active != nil
        let projectNames = Dictionary(inputs.projects.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        let runningTask = inputs.tasks.first { $0.id == inputs.active?.taskId }
        hasProjects = !inputs.projects.isEmpty
        project = query.project
        isGrouped = hasProjects && query.taskName.isEmpty
        header = QuickTrackHeader(
            taskID: inputs.active?.taskId,
            title: isRunning
                ? inputs.runningTaskName : inputs.isConfirmed ? "Not tracking" : inputs.connectionStatusText,
            projectName: runningTask?.projectId.flatMap { projectNames[$0] },
            elapsedText: isRunning ? inputs.elapsedText : nil, isRunning: isRunning,
            isUnavailable: inputs.isUnavailable,
            canStop: isRunning && inputs.canStopTracking && !inputs.isStale,
            totalText: inputs.dayTotalText, totalsExplanation: inputs.totalsExplanation)
        var lines: [String] = []
        if inputs.isStale && inputs.isConfirmed {
            lines.append(inputs.connectionStatusText)
            lines.append("Showing last confirmed state")
        }
        lines.append(contentsOf: [inputs.autoPauseStatusText, inputs.trackingError].compactMap { $0 })
        lines.append(contentsOf: messages)
        statusLines = lines
        let tasksByID = Dictionary(inputs.tasks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let runningTaskID = inputs.active?.taskId
        let picked = query.project?.picked
        let isInPicked = { (task: TaskItem) in picked?.contains(task) ?? true }
        let found = results.compactMap { tasksByID[$0] }.filter { !$0.archived && isInPicked($0) }
        let matches = found.filter { $0.id != runningTaskID }
        let workedToday = { (task: TaskItem) in (inputs.taskDurations[task.id] ?? 0) > 0 }
        // Without a task name, today's tasks come first. Both groups keep the search's rank order.
        var ordered =
            query.taskName.isEmpty ? matches.filter(workedToday) + matches.filter { !workedToday($0) } : matches
        if isGrouped {
            let byProject = Dictionary(grouping: ordered, by: \.projectId)
            ordered = (inputs.projects.map(\.id) + [nil]).flatMap { byProject[$0] ?? [] }
        }
        var rows: [QuickTrackTask] = []
        for task in ordered {
            let projectName = task.projectId.flatMap { projectNames[$0] } ?? QuickTrackProject.noProject.title
            let startsGroup = isGrouped && (rows.isEmpty || rows.last?.task.projectId != task.projectId)
            rows.append(
                QuickTrackTask(
                    task: task, durationText: workedToday(task) ? inputs.durationText(taskID: task.id) : nil,
                    canStart: !inputs.isStale && inputs.startableTaskIDs.contains(task.id),
                    projectName: hasProjects ? projectName : nil, heading: startsGroup ? projectName : nil))
        }
        tasks = rows
        emptyText = inputs.isConfirmed ? Self.emptyText(query) : inputs.isUnavailable ? inputs.connectionStatusText : ""
        let name = query.taskName
        createProject = picked ?? .noProject
        let named = inputs.tasks.filter {
            !$0.archived && $0.name.lowercased() == name.lowercased() && isInPicked($0)
        }
        createName = name.isEmpty || (!named.isEmpty && !isCreating) ? nil : name
        canCreate = !inputs.isStale && !isCreating
        self.highlight = QuickTrackContent.resolve(
            highlight, foundTaskID: foundTaskID, query: query, tasks: tasks, createName: createName,
            headerSelectable: header.isRunning, canPreselectTask: !named.contains { $0.id == runningTaskID },
            canPreselectCreate: !searchFailed && !found.contains { $0.id == runningTaskID } && !createProject.isNew)
    }

    /// Whether Tab can open the since step on a task: only while a worklog runs and can stop.
    public var canPickStart: Bool { header.canStop }

    /// The project that the create row shows, or `nil` while no project exists.
    public var createProjectText: String? {
        guard hasProjects else { return nil }
        return createProject.isNew ? "in new project \u{201C}\(createProject.title)\u{201D}" : createProject.title
    }

    private static func emptyText(_ query: QuickTrackQuery) -> String {
        guard query.taskName.isEmpty else { return "No matching tasks" }
        switch query.project?.picked {
        case nil: return "No tasks"
        case .new: return "Type a task name before the # to create both"
        case .noProject: return "No tasks to start without a project"
        case .existing(let project): return "No tasks to start in \(project.name)"
        }
    }

    /// Keeps a highlight that still exists. While the user types, the first match is highlighted, or the create row when
    /// no task matches. When only the running task matches, or it has the typed name, nothing is, because the user
    /// probably means that task. Neither is a create row that also creates a project.
    /// After a failed search nothing is either, because a task may match.
    private static func resolve(
        _ highlight: QuickTrackHighlight?, foundTaskID: String?, query: QuickTrackQuery, tasks: [QuickTrackTask],
        createName: String?, headerSelectable: Bool, canPreselectTask: Bool, canPreselectCreate: Bool
    ) -> QuickTrackHighlight? {
        switch highlight {
        case .header where headerSelectable: return .header
        case .task(let id) where tasks.contains(where: { $0.id == id }): return .task(id)
        case .create where createName != nil: return .create
        default:
            guard !query.isBlank else { return nil }
            if let match = tasks.first(where: { $0.id == foundTaskID }) ?? tasks.first {
                return canPreselectTask ? .task(match.id) : nil
            }
            return createName != nil && canPreselectCreate ? .create : nil
        }
    }

    /// Whether `row` is on screen in this content.
    func hasRow(_ row: QuickTrackHighlight) -> Bool {
        switch row {
        case .header: return header.isRunning
        case .task(let id): return tasks.contains { $0.id == id }
        case .create: return createName != nil
        }
    }

    /// The highlight one row below or above the current one. The header sits above the first task while a task
    /// runs. Moving past either end keeps the highlight where it is.
    func movingHighlight(down: Bool) -> QuickTrackHighlight? {
        var rows: [QuickTrackHighlight] = header.isRunning ? [.header] : []
        rows += tasks.map { .task($0.id) }
        if createName != nil { rows.append(.create) }
        guard let current = highlight, let index = rows.firstIndex(of: current) else {
            // With nothing highlighted, down picks the first row below the header and up the header.
            if down { return rows.first { $0 != .header } }
            return header.isRunning ? .header : nil
        }
        let next = down ? index + 1 : index - 1
        return rows.indices.contains(next) ? rows[next] : current
    }
}
