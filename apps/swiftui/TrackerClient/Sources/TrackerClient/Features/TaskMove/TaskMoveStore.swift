import Foundation
import Observation

/// Moves one or several tasks to another project, to none or to a new one, and holds the New project dialog.
///
/// Several tasks move one after the other, as one save each, and the first failure stops the rest. The task list reloads
/// once at the end. A move expands the project in the sidebar and turns off a filter that hides it, so the tasks stay
/// visible. The menus and drops in the sidebar call `move` for a project that exists. A failure shows as an alert.
/// `openNewProject` opens the dialog, which saves the project and then moves the tasks. The project and the moved tasks
/// stay when a move fails, and the next try only repeats the missing moves.
///
/// Closing leaves the dialog's content in place, because SwiftUI renders the sheet during its dismissal animation.
/// `openNewProject` replaces it.
@Observable
public final class TaskMoveStore {
    public private(set) var isPresented = false {
        didSet { updateGate() }
    }
    /// Why the last move without the dialog failed, and how many of several tasks moved before.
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

    /// Whether tasks can move: no dialog or alert shows, the connection is confirmed and no move runs.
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
            let result = await saveMoves(of: tasks, to: projectID, occurredAt: occurredAt)
            await reloadAfterWrite({})
            isSubmitting = false
            moveError = result.failure.map { message(for: $0, moved: result.moved, of: tasks.count) }
        }
    }

    /// Hides `moveError`.
    public func dismissMoveError() { moveError = nil }

    /// Opens the dialog that moves `tasks` to a new project.
    public func openNewProject(for tasks: [TaskItem]) {
        guard canMove else { return }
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
            var result: (moved: Int, failure: MoveFailure?) = (0, nil)
            do {
                if createdProject == nil {
                    createdProject = try await projects.create(name: newProjectName, occurredAt: occurredAt)
                }
                result = await saveMoves(of: missing, to: createdProject?.id, occurredAt: occurredAt)
                if let failure = result.failure { throw failure.error }
                isPresented = false
            } catch {
                self.error = ProjectStore.message(
                    for: error, createdProject: createdProject, unsaved: "the task wasn't moved")
                if let createdProject, let failure = result.failure, tasks.count > 1 {
                    let moved = tasks.count - missing.count + result.moved
                    self.error =
                        "The project \"\(createdProject.name)\" was created. "
                        + message(for: failure, moved: moved, of: tasks.count)
                }
            }
            isSubmitting = false
            await reloadAfterWrite({})
        }
    }

    private struct MoveFailure {
        let task: TaskItem
        let error: any Error
    }

    /// Moves `tasks` one after the other and stops at the first failure. Returns how many moved. Once one did, the
    /// sidebar shows the new project, and those of the tasks that didn't move, so they can be tried again.
    private func saveMoves(of tasks: [TaskItem], to projectID: String?, occurredAt: String) async
        -> (moved: Int, failure: MoveFailure?)
    {
        var moved = 0
        var failure: MoveFailure?
        for task in tasks {
            do {
                _ = try await client.moveTask(
                    taskID: task.id, expectedProjectID: task.projectId, projectID: projectID, occurredAt: occurredAt)
                moved += 1
            } catch {
                failure = MoveFailure(task: task, error: error)
                break
            }
        }
        if moved > 0 {
            catalog.acceptMove(of: Set(tasks.prefix(moved).map(\.id)), to: projectID)
            groups.expand(projectIDs: Set(tasks.dropFirst(moved).map(\.projectId) + [projectID]))
        }
        return (moved, failure)
    }

    /// Why a move failed. For several tasks, it also says how many moved and which one didn't.
    private func message(for failure: MoveFailure, moved: Int, of count: Int) -> String {
        let reason = writeFailure(failure.error).localizedDescription
        return count == 1 ? reason : "\(moved) of \(count) tasks moved. \"\(failure.task.name)\": \(reason)"
    }

    private func updateGate() {
        gate.update(self, kind: isPresented ? .sheet : .alert, isShown: isPresented || moveError != nil)
    }
}
