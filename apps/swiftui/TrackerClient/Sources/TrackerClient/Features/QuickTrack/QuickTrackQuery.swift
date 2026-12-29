import Foundation

/// A project that the typed text can mean, or the project of a task that the dialog creates.
public enum QuickTrackProject: Equatable, Sendable {
    case noProject
    case existing(ProjectItem)
    /// A project with this name, which doesn't exist yet.
    case new(String)

    public var title: String {
        switch self {
        case .noProject: "No project"
        case .existing(let project): project.name
        case .new(let name): name
        }
    }

    /// Whether the project doesn't exist yet.
    public var isNew: Bool {
        if case .new = self { true } else { false }
    }

    /// Whether `task` belongs here. No task belongs to a project that doesn't exist yet.
    func contains(_ task: TaskItem) -> Bool {
        switch self {
        case .noProject: task.projectId == nil
        case .existing(let project): task.projectId == project.id
        case .new: false
        }
    }
}

/// One of the other projects that the typed text can mean.
public struct QuickTrackProjectMatch: Equatable, Identifiable, Sendable {
    public let project: QuickTrackProject
    /// The search text that picks the project for the same task.
    public let text: String

    public var id: String { text }
}

/// The projects that the text after a `#` can mean.
public struct QuickTrackProjectChoice: Equatable, Sendable {
    /// The project in effect, or `nil` right after the `#`.
    public let picked: QuickTrackProject?
    /// The other matches, best first.
    public let others: [QuickTrackProjectMatch]
}

/// The search text, read as a task name and a project.
struct QuickTrackQuery: Equatable {
    var taskName = ""
    /// `nil` when the text names no project.
    var project: QuickTrackProjectChoice?

    /// Whether the text limits the list. A `#` alone doesn't yet.
    var isBlank: Bool { taskName.isEmpty && project?.picked == nil }

    /// The project to search, or `nil` for a new project, which has no tasks.
    var searchedProject: SearchedProject? {
        switch project?.picked {
        case nil: .any
        case .noProject: .withoutProject
        case .existing(let project): .project(project.id)
        case .new: nil
        }
    }

    /// Asks the Rust core what `text` means (ADR 0075). `projects` starts with the one that wins among equal matches.
    /// Text the core can't read is all task name.
    @MainActor static func read(_ text: String, projects: [ProjectItem], rules: any WorklogRules) -> Self {
        let plain = Self(taskName: TaskNameEditingPolicy.normalized(text))
        // Only a # names a project, so the usual text needs no call.
        guard text.contains("#") else { return plain }
        let request = TaskQueryRequest(text: text, projects: projects.map { .init(id: $0.id, name: $0.name) })
        guard let answer: TaskQueryAnswer = try? askWorklogRules(rules.readTaskQuery, request) else { return plain }
        return Self(
            taskName: answer.taskName,
            project: answer.project.map { project in
                let matches = project.matches.compactMap { match -> QuickTrackProjectMatch? in
                    guard let id = match.project else { return .init(project: .noProject, text: match.text) }
                    return projects.first { $0.id == id }.map { .init(project: .existing($0), text: match.text) }
                }
                if project.text.isEmpty { return QuickTrackProjectChoice(picked: nil, others: matches) }
                return QuickTrackProjectChoice(
                    picked: matches.first?.project ?? .new(project.text), others: Array(matches.dropFirst()))
            })
    }
}

/// The request of `tt_bridge_read_task_query`.
struct TaskQueryRequest: Codable {
    struct Project: Codable {
        let id: String
        let name: String
    }

    let text: String
    let projects: [Project]
}

/// The answer of `tt_bridge_read_task_query`.
struct TaskQueryAnswer: Codable {
    struct Project: Codable {
        let text: String
        /// Best first.
        let matches: [Match]
    }

    struct Match: Codable {
        /// The project's ID, or `nil` for no project.
        let project: String?
        let text: String
    }

    let taskName: String
    let project: Project?
}
