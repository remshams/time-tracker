import Foundation
import Observation

/// Holds every project for the whole app, sorted by name, and the default project for new tasks. Creates and renames
/// projects.
///
/// The projects come with each task list, so `TrackerSync` writes them here together with the tasks. Views and the
/// dialog stores read them. The list is assigned only when it changes, so an unchanged poll redraws nothing.
@Observable
public final class ProjectStore: ChangeGuardedStore {
    /// Every project, archived ones included, because their tasks keep them.
    public private(set) var projects: [ProjectItem] = []
    /// The saved default project, which the current data source may not have.
    private var defaultProjectID: String?
    private let client: any TrackerClient
    private let defaultProjectRepository: (any DefaultProjectRepository)?

    init(client: any TrackerClient, defaultProjectRepository: (any DefaultProjectRepository)? = nil) {
        self.client = client
        self.defaultProjectRepository = defaultProjectRepository
        defaultProjectID = defaultProjectRepository?.load()
    }

    /// The projects that take tasks, which leaves out the archived ones.
    public var openProjects: [ProjectItem] { projects.filter(\.takesTasks) }

    /// The project that new tasks go to unless the user picks another one, or `nil` for none. It is `nil` too while the
    /// chosen project is archived or the current data source doesn't have it. The choice stays saved, so it applies
    /// again once the project is back.
    public var defaultProject: ProjectItem? { openProjects.first { $0.id == defaultProjectID } }

    /// Changes the project that new tasks go to and saves the choice on this Mac.
    public func setDefaultProject(id: String?) {
        guard id != defaultProjectID else { return }
        defaultProjectID = id
        defaultProjectRepository?.save(id)
    }

    /// The project of `task`, or `nil` without one.
    public func project(of task: TaskItem) -> ProjectItem? {
        projects.first { $0.id == task.projectId }
    }

    /// The name of the project `projectID`, or `nil` without one.
    public func name(projectID: String?) -> String? {
        projects.first { $0.id == projectID }?.name
    }

    /// The name of `task` with its project, such as "Code review · Acme", or the name alone without one.
    public func title(of task: TaskItem) -> String {
        [task.name, name(projectID: task.projectId)].compactMap(\.self).joined(separator: " · ")
    }

    /// Creates a project and adds it to the list, so it shows even when the next reload fails. The caller reloads the
    /// task list and shows a failure.
    func create(name: String, occurredAt: String) async throws -> ProjectItem {
        let created = try await client.createProject(name: name, occurredAt: occurredAt).project
        setSorted(projects + [created])
        return created
    }

    /// Renames `project`, as the user saw it, and shows the new name even when the next reload fails. The caller
    /// reloads the task list and shows a failure.
    func rename(_ project: ProjectItem, to name: String, occurredAt: String) async throws {
        let renamed = try await client.renameProject(
            projectID: project.id, expectedName: project.name, name: name, occurredAt: occurredAt
        ).project
        setSorted(projects.map { $0.id == renamed.id ? renamed : $0 })
    }

    /// Takes in the projects of a loaded task list.
    func acceptTaskList(projects: [ProjectItem]) {
        setSorted(projects)
    }

    private func setSorted(_ newProjects: [ProjectItem]) {
        set(
            \.projects,
            newProjects.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending })
    }

    /// Why a dialog that saves a new project and then its task failed. After the project was saved, the message says
    /// so, and adds `unsaved`, such as "the task wasn't moved", unless the task's save is uncertain.
    static func message(for error: Error, createdProject: ProjectItem?, unsaved: String) -> String {
        let reason = writeFailure(error).localizedDescription
        guard let createdProject else { return reason }
        let uncertain = (error as? BridgeFailure)?.uncertain == true
        return "The project \"\(createdProject.name)\" was created\(uncertain ? "" : ", but \(unsaved)"). \(reason)"
    }
}
