import Foundation

public struct TrackerMenuTask: Identifiable, Equatable {
    public let task: TaskItem
    public let projectName: String?
    public let durationText: DurationLineText
    public let isRunning: Bool
    public let canStart: Bool
    public var id: String { task.id }
}

/// A project's time today below the total, or the time without a project.
public struct TrackerMenuProject: Equatable {
    /// `nil` for the time without a project.
    public let projectID: String?
    public let name: String
    public let durationText: DurationLineText
}

public struct TrackerMenuContent: Equatable {
    public let connectionSettings: ConnectionSettings
    public let connectionStatusText: String
    public let isStale: Bool
    /// Whether the menu shows a state that the tracker confirmed before it became unavailable.
    public let showsLastConfirmedState: Bool
    public let runningTaskName: String
    public let runningProjectName: String?
    public let autoPauseStatusText: String?
    public let trackingError: String?
    public let activeWorklogID: String?
    public let elapsedText: DurationLineText?
    public let canStopTracking: Bool
    public let dailyTotalsStatus: DailyTotalsStatus
    public let totalText: DurationLineText
    public let totalsExplanation: String
    /// The projects with time today, most time first, and then the time without a project. Empty while no project has
    /// time today, because the total then says it all.
    public let projects: [TrackerMenuProject]
    public let todayTasks: [TrackerMenuTask]
    public let otherTasks: [TrackerMenuTask]

    init(_ inputs: TrackerMenuInputs) {
        connectionSettings = inputs.connectionSettings
        connectionStatusText = inputs.connectionStatusText
        isStale = inputs.isStale
        showsLastConfirmedState = inputs.isStale && inputs.isConfirmed
        runningTaskName = inputs.runningTaskName
        runningProjectName = inputs.runningProjectName
        autoPauseStatusText = inputs.autoPauseStatusText
        trackingError = inputs.trackingError
        activeWorklogID = inputs.active?.id
        elapsedText = inputs.active == nil ? nil : inputs.elapsedText
        canStopTracking = inputs.canStopTracking
        dailyTotalsStatus = inputs.dailyTotalsStatus
        totalText = inputs.dayTotalText
        totalsExplanation = inputs.totalsExplanation
        projects = Self.projects(inputs)
        // Both sections keep the catalog's task order.
        let today = inputs.tasks.filter { (inputs.taskDurations[$0.id] ?? 0) > 0 }
        let todayIDs = Set(today.map(\.id))
        todayTasks = today.map { Self.entry($0, inputs: inputs) }
        otherTasks = inputs.tasks.filter { Self.isOtherTask($0, todayIDs: todayIDs) }
            .map { Self.entry($0, inputs: inputs) }
    }

    private static func projects(_ inputs: TrackerMenuInputs) -> [TrackerMenuProject] {
        guard inputs.projectTotals.contains(where: { $0.projectID != nil }) else { return [] }
        return inputs.projectTotals.map { total in
            TrackerMenuProject(
                projectID: total.projectID,
                name: inputs.projects.first { $0.id == total.projectID }?.name ?? "No project",
                durationText: inputs.durationText(projectID: total.projectID))
        }
    }

    private static func isOtherTask(_ task: TaskItem, todayIDs: Set<String>) -> Bool {
        !task.archived && !todayIDs.contains(task.id)
    }

    private static func entry(_ task: TaskItem, inputs: TrackerMenuInputs) -> TrackerMenuTask {
        TrackerMenuTask(
            task: task, projectName: inputs.projects.first { $0.id == task.projectId }?.name,
            durationText: inputs.durationText(taskID: task.id),
            isRunning: inputs.active?.taskId == task.id,
            canStart: inputs.startableTaskIDs.contains(task.id))
    }
}

public struct TrackerMenuLabelContent: Equatable {
    public let indicator: TaskIndicator
    public let status: String
    public let totalText: String?
    /// What VoiceOver reads for `totalText`, such as "1 hour, 4 minutes".
    public let spokenTotal: String?
    public let help: String

    init(_ inputs: TrackerMenuInputs, showDailyTotal: Bool) {
        let lastTrackedTaskID = inputs.lastTrackedTaskID
        let lastTrackedTask = lastTrackedTaskID.flatMap { id in inputs.tasks.first { $0.id == id } }
        indicator = TaskIndicator(
            taskID: inputs.active?.taskId ?? lastTrackedTaskID,
            isRunning: inputs.active != nil, isStale: inputs.isStale)
        if !inputs.isConfirmed {
            status = "Tracking status unavailable"
        } else if inputs.isStale {
            let name = lastTrackedTask?.name ?? Self.unavailableTaskName(lastTrackedTaskID)
            status =
                name.map { "Tracking status unavailable. Last confirmed task: \($0)" }
                ?? "Tracking status unavailable. No task tracked yet"
        } else if inputs.active != nil {
            status = "Tracking: \(inputs.runningTaskName)"
        } else if let task = lastTrackedTask {
            status = "Stopped. Last tracked: \(task.name)"
        } else if lastTrackedTaskID != nil {
            status = "Stopped. Last tracked task is no longer available"
        } else {
            status = "No task tracked yet"
        }
        if showDailyTotal {
            let total: String
            if let duration = inputs.dayTotal {
                // The status item shows hours and minutes only, so it changes once a minute.
                let minutes = wholeSeconds(duration) / 60
                let text = String(format: "%d:%02d", minutes / 60, minutes % 60)
                total = Self.totalLabel(text, status: inputs.dailyTotalsStatus)
                let spoken = minutes == 0 ? "0 minutes" : spokenDuration(minutes * 60)
                spokenTotal = inputs.dailyTotalsStatus == .cached ? "about \(spoken)" : spoken
            } else {
                total = "-"
                spokenTotal = "-"
            }
            totalText = total
            help = "\(status)\nTotal today: \(total)\n\(inputs.totalsExplanation)"
        } else {
            totalText = nil
            spokenTotal = nil
            help = status
        }
    }

    private static func unavailableTaskName(_ taskID: String?) -> String? {
        taskID == nil ? nil : "Unavailable task"
    }

    private static func totalLabel(_ text: String, status: DailyTotalsStatus) -> String {
        status == .cached ? "~\(text)" : text
    }
}
