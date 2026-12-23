import Foundation
import Observation

/// Moves a task to another project, to none or to a new one, and holds the New project dialog.
///
/// The menus call `move` for a project that exists, and a failure shows as an alert. `openNewProject` opens the dialog,
/// which saves the project and then moves the task, as two separate saves. The project stays when the move fails, and
/// the next try only repeats the move.
///
/// Closing leaves the dialog's content in place, because SwiftUI renders the sheet during its dismissal animation.
/// `openNewProject` replaces it.
@Observable
public final class TaskMoveStore {
    public private(set) var isPresented = false {
        didSet { updateGate() }
    }
    /// Why the last move from a menu failed.
    public private(set) var moveError: String? {
        didSet { updateGate() }
    }
    /// The task the dialog moves, as the menu showed it.
    public private(set) var task: TaskItem?
    public private(set) var newProjectName = ""
    /// The project the dialog saved before its move failed.
    public private(set) var createdProject: ProjectItem?
    public private(set) var isSubmitting = false
    /// Why the dialog's last try failed.
    public private(set) var error: String?

    private let client: any TrackerClient
    private let clock: any TrackerClock
    private let projects: ProjectStore
    private let gate: PresentationGate
    private let reloadAfterWrite: @MainActor (_ then: () -> Void) async -> Void

    init(
        client: any TrackerClient, clock: any TrackerClock, projects: ProjectStore, gate: PresentationGate,
        reloadAfterWrite: @escaping @MainActor (_ then: () -> Void) async -> Void
    ) {
        self.client = client
        self.clock = clock
        self.projects = projects
        self.gate = gate
        self.reloadAfterWrite = reloadAfterWrite
    }

    /// Whether the menus can move a task: no dialog or alert shows, the connection is confirmed and no move runs.
    public var canMove: Bool { gate.canPresent && !isSubmitting }

    /// Moves `task` to the project `projectID`, or to none when it is `nil`. The error shows after the reload, so the
    /// alert appears over the current state.
    public func move(_ task: TaskItem, to projectID: String?) {
        guard canMove, projectID != task.projectId else { return }
        isSubmitting = true
        let occurredAt = formatTimestamp(clock.now)
        Task { [weak self] in
            guard let self else { return }
            var failure: String?
            do {
                _ = try await client.moveTask(
                    taskID: task.id, expectedProjectID: task.projectId, projectID: projectID, occurredAt: occurredAt)
            } catch {
                failure = writeFailure(error).localizedDescription
            }
            await reloadAfterWrite({})
            isSubmitting = false
            moveError = failure
        }
    }

    /// Hides the error of a move from a menu.
    public func dismissMoveError() { moveError = nil }

    /// Opens the dialog that moves `task` to a new project.
    public func openNewProject(for task: TaskItem) {
        guard canMove else { return }
        self.task = task
        newProjectName = ""
        createdProject = nil
        error = nil
        isPresented = true
    }

    public var canSubmit: Bool {
        isPresented && !isSubmitting && !TaskNameEditingPolicy.normalized(newProjectName).isEmpty
    }

    /// Changes the new project's name until the project is saved.
    public func setNewProjectName(_ value: String) {
        guard isPresented, !isSubmitting, createdProject == nil, value != newProjectName else { return }
        newProjectName = value
        error = nil
    }

    public func cancel() {
        guard !isSubmitting else { return }
        isPresented = false
    }

    /// Saves the project, unless an earlier try did, and moves the task to it.
    public func submit() {
        guard canSubmit, let task else { return }
        isSubmitting = true
        error = nil
        let occurredAt = formatTimestamp(clock.now)
        Task { [weak self] in
            guard let self else { return }
            do {
                if createdProject == nil {
                    createdProject = try await projects.create(name: newProjectName, occurredAt: occurredAt)
                }
                _ = try await client.moveTask(
                    taskID: task.id, expectedProjectID: task.projectId, projectID: createdProject?.id,
                    occurredAt: occurredAt)
                isPresented = false
            } catch {
                self.error = message(for: error)
            }
            isSubmitting = false
            await reloadAfterWrite({})
        }
    }

    /// Why the dialog's try failed. After the project was saved, the message says so, and that the task wasn't moved
    /// unless its move is uncertain.
    private func message(for error: Error) -> String {
        let reason = writeFailure(error).localizedDescription
        guard let createdProject else { return reason }
        let uncertain = (error as? BridgeFailure)?.uncertain == true
        return
            "The project \"\(createdProject.name)\" was created\(uncertain ? "" : ", but the task wasn't moved"). \(reason)"
    }

    private func updateGate() {
        gate.update(self, kind: isPresented ? .sheet : .alert, isShown: isPresented || moveError != nil)
    }
}
