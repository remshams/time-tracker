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
    public private(set) var project = TaskCreationProject.none
    public private(set) var newProjectName = ""
    public private(set) var isSubmitting = false
    public private(set) var error: String?

    private let client: any TrackerClient
    private let clock: any TrackerClock
    private let projects: ProjectStore
    private let gate: PresentationGate
    private let showTask: @MainActor (TaskItem) -> Void
    private let reloadAfterWrite: @MainActor (_ then: () -> Void) async -> Void

    init(
        client: any TrackerClient, clock: any TrackerClock, projects: ProjectStore, gate: PresentationGate,
        showTask: @escaping @MainActor (TaskItem) -> Void,
        reloadAfterWrite: @escaping @MainActor (_ then: () -> Void) async -> Void
    ) {
        self.client = client
        self.clock = clock
        self.projects = projects
        self.gate = gate
        self.showTask = showTask
        self.reloadAfterWrite = reloadAfterWrite
    }

    public var canSubmit: Bool {
        isPresented && !isSubmitting && !TaskNameEditingPolicy.normalized(name).isEmpty
            && (project != .new || !TaskNameEditingPolicy.normalized(newProjectName).isEmpty)
    }

    public func open() {
        guard gate.canPresent else { return }
        name = ""
        project = .none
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
                }
                self.error = Self.message(for: error, createdProject: createdProject)
                isSubmitting = false
                await reloadAfterWrite({})
            }
        }
    }

    private var selectedProjectID: String? {
        guard case .existing(let id) = project else { return nil }
        return id
    }

    /// Why Create failed. After the project was saved, the message says so, and that the task wasn't unless its save
    /// is uncertain.
    private static func message(for error: Error, createdProject: ProjectItem?) -> String {
        let reason = writeFailure(error).localizedDescription
        guard let createdProject else { return reason }
        let uncertain = (error as? BridgeFailure)?.uncertain == true
        return
            "The project \"\(createdProject.name)\" was created\(uncertain ? "" : ", but the task wasn't"). \(reason)"
    }
}
