import Foundation
import Observation

/// The project field of the New task dialog.
public enum TaskCreationProject: Hashable, Sendable {
    case none
    /// The project with this ID.
    case existing(String)
    /// A project that Create saves before the task.
    case new
}

/// A text field of the New task dialog.
public enum TaskCreationField: Sendable {
    case name, newProjectName
}

/// Holds the task creation dialog and sends its requests. A new project and the task are two separate saves, so the
/// project stays when the task fails, and the dialog then selects it for the next try.
///
/// The sheet, the context menus and the sidebar toolbar read this store from the SwiftUI environment. Closing leaves
/// the content in place, because SwiftUI renders the sheet during its dismissal animation. `open` replaces it.
@Observable
public final class TaskCreationStore {
    public private(set) var isPresented = false {
        didSet { gate.update(self, isShown: isPresented) }
    }
    public private(set) var name = ""
    /// The chosen project, or none while it takes no tasks, for example because the connection changed while the dialog
    /// shows.
    public private(set) var project: TaskCreationProject {
        get {
            guard case .existing(let id) = chosenProject else { return chosenProject }
            return projects.openProjects.contains { $0.id == id } ? chosenProject : .none
        }
        set { chosenProject = newValue }
    }
    private var chosenProject = TaskCreationProject.none
    public private(set) var newProjectName = ""
    public private(set) var isSubmitting = false
    public private(set) var error: String? {
        didSet { if error == nil { refusedField = nil } }
    }
    /// The field that takes the focus after `error`: the refused one, or the name when the new project was saved and its
    /// field is gone. `nil` while it isn't clear which field was refused.
    public private(set) var refusedField: TaskCreationField?

    private let client: any TrackerClient
    private let clock: any TrackerClock
    private let projects: ProjectStore
    private let groups: TaskGroupStore
    private let gate: PresentationGate
    private let showTask: @MainActor (TaskItem) -> Void
    private let reloadAfterWrite: @MainActor (_ then: () -> Void) async -> Void

    init(
        client: any TrackerClient, clock: any TrackerClock, projects: ProjectStore, groups: TaskGroupStore,
        gate: PresentationGate,
        showTask: @escaping @MainActor (TaskItem) -> Void,
        reloadAfterWrite: @escaping @MainActor (_ then: () -> Void) async -> Void
    ) {
        self.client = client
        self.clock = clock
        self.projects = projects
        self.groups = groups
        self.gate = gate
        self.showTask = showTask
        self.reloadAfterWrite = reloadAfterWrite
    }

    public var canSubmit: Bool {
        isPresented && !isSubmitting && !TaskNameEditingPolicy.normalized(name).isEmpty
            && (project != .new || !TaskNameEditingPolicy.normalized(newProjectName).isEmpty)
    }

    /// Opens the dialog with the project of the sidebar's filter chosen, or the default project without a filter.
    public func open() {
        guard let filter = groups.filter else { return open(projectID: projects.defaultProject?.id) }
        open(projectID: filter.projectID)
    }

    /// Opens the dialog with the project `projectID` chosen, or none when it is `nil`.
    public func open(projectID: String?) {
        guard gate.canPresent else { return }
        name = ""
        project = projectID.map(TaskCreationProject.existing) ?? TaskCreationProject.none
        newProjectName = ""
        error = nil
        isPresented = true
    }

    public func setName(_ value: String) {
        guard isPresented, !isSubmitting, value != name else { return }
        name = value
        error = nil
    }

    public func setProject(_ value: TaskCreationProject) {
        guard isPresented, !isSubmitting, value != project else { return }
        project = value
        error = nil
    }

    public func setNewProjectName(_ value: String) {
        guard isPresented, !isSubmitting, value != newProjectName else { return }
        newProjectName = value
        error = nil
    }

    public func cancel() {
        guard !isSubmitting else { return }
        isPresented = false
    }

    public func submit() {
        guard canSubmit else { return }
        if let message = TaskNameEditingPolicy.transportError(name) {
            error = message
            refusedField = .name
            return
        }
        isSubmitting = true
        error = nil
        let occurredAt = formatTimestamp(clock.now)
        Task { [weak self] in
            guard let self else { return }
            var createdProject: ProjectItem?
            do {
                if project == .new {
                    createdProject = try await projects.create(name: newProjectName, occurredAt: occurredAt)
                }
                let created = try await client.createTask(
                    name: name, projectID: createdProject?.id ?? selectedProjectID, occurredAt: occurredAt
                ).task
                isPresented = false
                isSubmitting = false
                await reloadAfterWrite { self.showTask(created) }
            } catch {
                if let createdProject {
                    project = .existing(createdProject.id)
                    newProjectName = ""
                    // The field for the new project's name, which can have the focus, is gone.
                    refusedField = .name
                } else {
                    refusedField = refusedField(by: error)
                }
                self.error = ProjectStore.message(
                    for: error, createdProject: createdProject, unsaved: "the task wasn't")
                isSubmitting = false
                await reloadAfterWrite({})
            }
        }
    }

    /// The field that the tracker refused with `error`, or `nil` when that isn't clear.
    private func refusedField(by error: Error) -> TaskCreationField? {
        guard (error as? BridgeFailure)?.isConnectionFailure == false else { return nil }
        switch project {
        case .none: return .name
        case .new: return .newProjectName
        // The project can be the reason too, for example when it was archived elsewhere.
        case .existing: return nil
        }
    }

    private var selectedProjectID: String? {
        guard case .existing(let id) = project else { return nil }
        return id
    }
}
