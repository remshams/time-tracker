import Foundation
import Observation

/// Moves one or several tasks to another project, to none or to a new one, and holds the New project dialog.
///
/// Several tasks move one after the other, as one save each, and the first failure stops the rest. The task list reloads
/// once at the end. A move expands the project in the sidebar and turns off a filter that hides it, so the tasks stay
/// visible. The menus call `move` for a project that exists. A failure shows as an alert. `openNewProject` opens the
/// dialog, which saves the project and then moves the tasks. The project and the moved tasks stay when a move fails, and
/// the next try only repeats the missing moves.
///
/// Closing leaves the dialog's content in place, because SwiftUI renders the sheet during its dismissal animation.
/// `openNewProject` replaces it.
@Observable
public final class TaskMoveStore {
    public private(set) var isPresented = false {
        didSet { updateGate() }
    }
    /// Why the last move from a menu failed, and how many of several tasks moved before.
    public private(set) var moveError: String? {
        didSet { updateGate() }
    }
    /// The tasks the dialog moves, as the menu showed them.
    public private(set) var tasks: [TaskItem] = []
    public private(set) var newProjectName = ""
    /// The project the dialog saved before a move failed.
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

    /// Whether the menus can move tasks: no dialog or alert shows, the connection is confirmed and no move runs.
    public var canMove: Bool { gate.canPresent && !isSubmitting }

    /// Moves `tasks` to the project `projectID`, or to none when it is `nil`, and leaves out those that are there
    /// already. The error shows after the reload, so the alert appears over the current state.
    public func move(_ tasks: [TaskItem], to projectID: String?) {
        let tasks = tasks.filter { $0.projectId != projectID }
        guard canMove, !tasks.isEmpty else { return }
        isSubmitting = true
        let occurredAt = formatTimestamp(clock.now)
        Task { [weak self] in
            guard let self else { return }
            var message: String?
            if let failure = await saveMoves(of: tasks, to: projectID, occurredAt: occurredAt) {
                message = writeFailure(failure.error).localizedDescription
                if tasks.count > 1, let reason = message {
                    message = "\(failure.moved) of \(tasks.count) tasks moved. \"\(failure.task.name)\": \(reason)"
                }
            }
            await reloadAfterWrite({})
            isSubmitting = false
            moveError = message
        }
    }

    /// Hides the error of a move from a menu.
    public func dismissMoveError() { moveError = nil }

    /// Opens the dialog that moves `tasks` to a new project.
    public func openNewProject(for tasks: [TaskItem]) {
        guard canMove, !tasks.isEmpty else { return }
        self.tasks = tasks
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

    /// Saves the project, unless an earlier try did, and moves the tasks to it. Reloaded tasks that are already there
    /// moved in an earlier try, perhaps without an answer, so they are left out, and without any other the dialog
    /// closes.
    public func submit() {
        guard canSubmit else { return }
        let missing = tasks.filter { task in
            createdProject == nil || catalog.tasks.first { $0.id == task.id }?.projectId != createdProject?.id
        }
        if missing.isEmpty {
            groups.expand(projectID: createdProject?.id)
            isPresented = false
            return
        }
        isSubmitting = true
        error = nil
        let occurredAt = formatTimestamp(clock.now)
        Task { [weak self] in
            guard let self else { return }
            var moved = tasks.count - missing.count
            do {
                if createdProject == nil {
                    createdProject = try await projects.create(name: newProjectName, occurredAt: occurredAt)
                }
                if let failure = await saveMoves(of: missing, to: createdProject?.id, occurredAt: occurredAt) {
                    moved += failure.moved
                    throw failure.error
                }
                isPresented = false
            } catch {
                self.error = ProjectStore.message(
                    for: error, createdProject: createdProject,
                    unsaved: tasks.count == 1 ? "the task wasn't moved" : "only \(moved) of \(tasks.count) tasks moved")
            }
            isSubmitting = false
            await reloadAfterWrite({})
        }
    }

    /// Why a task's move failed, and how many tasks moved before it.
    private struct MoveFailure {
        let task: TaskItem
        let moved: Int
        let error: any Error
    }

    /// Moves `tasks` one after the other and stops at the first failure, which it returns. Once a task moved, the
    /// projects of all `tasks` show their rows, so those that didn't move can be tried again.
    private func saveMoves(of tasks: [TaskItem], to projectID: String?, occurredAt: String) async -> MoveFailure? {
        for (index, task) in tasks.enumerated() {
            do {
                _ = try await client.moveTask(
                    taskID: task.id, expectedProjectID: task.projectId, projectID: projectID, occurredAt: occurredAt)
            } catch {
                if index > 0 {
                    groups.expandAfterMove(projectIDs: Set(tasks[index...].map(\.projectId) + [projectID]))
                }
                return MoveFailure(task: task, moved: index, error: error)
            }
        }
        groups.expandAfterMove(projectIDs: [projectID])
        return nil
    }

    private func updateGate() {
        gate.update(self, kind: isPresented ? .sheet : .alert, isShown: isPresented || moveError != nil)
    }
}
