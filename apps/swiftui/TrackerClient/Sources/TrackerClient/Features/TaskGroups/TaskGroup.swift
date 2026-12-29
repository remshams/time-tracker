import Foundation

/// The only project whose tasks the sidebar shows, or the tasks without a project.
public struct ProjectFilter: Equatable, Sendable {
    /// `nil` for the tasks without a project.
    public let projectID: String?

    public init(projectID: String?) {
        self.projectID = projectID
    }
}

/// A project's tasks in the sidebar's current tab, or the tasks without a project.
public struct TaskGroup: Equatable, Identifiable {
    /// The ID of the group without a project. Project IDs are UUIDs, so none equals it.
    static let noProjectID = "none"

    /// `nil` for the tasks without a project.
    public let project: ProjectItem?
    /// The tasks in the catalog's order, also while the group is collapsed.
    public let tasks: [TaskItem]
    /// Whether the user can hide the tasks. A group without tasks has nothing to hide, and a filtered one shows them.
    public let canCollapse: Bool
    /// Whether the sidebar hides the tasks.
    public let isCollapsed: Bool
    /// Whether the heading offers a new task in the project.
    public let offersNewTask: Bool

    public var id: String { Self.id(projectID: project?.id) }
    public var title: String { project?.name ?? "No project" }
    /// The rows the sidebar shows.
    public var visibleTasks: [TaskItem] { isCollapsed ? [] : tasks }
    public var countText: String {
        switch tasks.count {
        case 0: "No tasks"
        case 1: "1 task"
        default: "\(tasks.count) tasks"
        }
    }

    static func id(projectID: String?) -> String { projectID ?? noProjectID }

    /// The running task when the collapsed group hides it, so the heading shows that it runs.
    public func hiddenRunningTask(activeTaskID: String?) -> TaskItem? {
        isCollapsed ? tasks.first { $0.id == activeTaskID } : nil
    }

    /// What VoiceOver reads after the title, such as "Collapsed, 3 tasks, 1 hour today, tracking Code review".
    public func accessibilityValue(seconds: Int?, runningTask: TaskItem?) -> String {
        var parts = canCollapse ? [isCollapsed ? "Collapsed" : "Expanded"] : []
        parts.append(countText)
        if let seconds { parts.append("\(spokenDuration(seconds)) today") }
        if let runningTask { parts.append("tracking \(runningTask.name)") }
        return parts.joined(separator: ", ")
    }
}
