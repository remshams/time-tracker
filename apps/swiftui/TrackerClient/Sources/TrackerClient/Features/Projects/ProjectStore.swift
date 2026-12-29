import Foundation
import Observation

/// Holds every project for the whole app, sorted by name, and creates and renames them.
///
/// The projects come with each task list, so `TrackerSync` writes them here together with the tasks. Views and the
/// dialog stores read them. The list is assigned only when it changes, so an unchanged poll redraws nothing.
@Observable
public final class ProjectStore: ChangeGuardedStore {
    /// Every project, archived ones included, because their tasks keep them.
    public private(set) var projects: [ProjectItem] = []
    private let client: any TrackerClient

    init(client: any TrackerClient) {
        self.client = client
    }

    /// The projects that take tasks, which leaves out the archived ones.
    public var openProjects: [ProjectItem] { projects.filter(\.takesTasks) }

    /// The project of `task`, or `nil` without one.
    public func project(of task: TaskItem) -> ProjectItem? {
        projects.first { $0.id == task.projectId }
    }

    /// The name of the project `projectID`, or `nil` without one.
    public func name(projectID: String?) -> String? {
        projects.first { $0.id == projectID }?.name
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
