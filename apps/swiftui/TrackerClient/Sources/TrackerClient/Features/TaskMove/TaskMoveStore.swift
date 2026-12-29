import Foundation
import Observation

/// Moves a task to another project, to none or to a new one, and holds the New project dialog.
///
/// A move expands the project in the sidebar and turns off a filter that hides it, so the task stays visible. The menus
/// call `move` for a project that exists. A failure shows as an alert. `openNewProject` opens the dialog, which saves the
/// project and then moves the task, as two separate saves. The project stays when the move fails, and the next try only
/// repeats the move.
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
    private let catalog: TaskCatalogStore
    private let projects: ProjectStore
    private let groups: TaskGroupStore
    private let gate: PresentationGate
    private let reloadAfterWrite: @MainActor (_ then: () -> Void) async -> Void

    init(
        client: any TrackerClient, clock: any TrackerClock, catalog: TaskCatalogStore, projects: ProjectStore,
        groups: TaskGroupStore, gate: PresentationGate,
        reloadAfterWrite: @escaping @MainActor (_ then: () -> Void) async -> Void
    ) {
        self.client = client
        self.clock = clock
        self.catalog = catalog
        self.projects = projects
        self.groups = groups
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
                groups.expand(projectID: projectID)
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

    /// Saves the project, unless an earlier try did, and moves the task to it. If the reloaded task is already there,
    /// an earlier move succeeded without an answer, so the dialog closes.
    public func submit() {
        guard canSubmit, let task else { return }
        if let createdProject, catalog.tasks.first(where: { $0.id == task.id })?.projectId == createdProject.id {
            groups.expand(projectID: createdProject.id)
            isPresented = false
            return
        }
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
                groups.expand(projectID: createdProject?.id)
                isPresented = false
            } catch {
                self.error = ProjectStore.message(
                    for: error, createdProject: createdProject, unsaved: "the task wasn't moved")
            }
            isSubmitting = false
            await reloadAfterWrite({})
        }
    }

    private func updateGate() {
        gate.update(self, kind: isPresented ? .sheet : .alert, isShown: isPresented || moveError != nil)
    }
}
