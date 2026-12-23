import Foundation
import Observation

/// Holds the Projects dialog, which lists the projects that aren't archived, adds new ones and renames one at a time.
///
/// The dialog stays open after a save. A failed save keeps what the user typed and shows its error at the field it
/// belongs to.
@Observable
public final class ProjectManagementStore {
    public private(set) var isPresented = false {
        didSet { gate.update(self, isShown: isPresented) }
    }
    public private(set) var newName = ""
    /// Why the last project wasn't added.
    public private(set) var addError: String?
    /// The project being renamed, as the list showed it when the rename began.
    public private(set) var renamedProject: ProjectItem?
    public private(set) var changedName = ""
    /// Why the last rename failed.
    public private(set) var renameError: String?
    public private(set) var isSubmitting = false

    private let clock: any TrackerClock
    private let projects: ProjectStore
    private let catalog: TaskCatalogStore
    private let gate: PresentationGate
    private let reloadAfterWrite: @MainActor (_ then: () -> Void) async -> Void

    init(
        clock: any TrackerClock, projects: ProjectStore, catalog: TaskCatalogStore, gate: PresentationGate,
        reloadAfterWrite: @escaping @MainActor (_ then: () -> Void) async -> Void
    ) {
        self.clock = clock
        self.projects = projects
        self.catalog = catalog
        self.gate = gate
        self.reloadAfterWrite = reloadAfterWrite
    }

    /// The number of tasks in `project`, archived ones included, because their time counts for the project too.
    public func taskCount(of project: ProjectItem) -> Int {
        catalog.tasks.count { $0.projectId == project.id }
    }

    public func open() {
        guard gate.canPresent else { return }
        newName = ""
        addError = nil
        endRename()
        isPresented = true
    }

    /// Closes the dialog and drops what wasn't saved.
    public func cancel() {
        guard !isSubmitting else { return }
        isPresented = false
    }

    public var canAdd: Bool { isPresented && !isSubmitting && !TaskNameEditingPolicy.normalized(newName).isEmpty }

    public func setNewName(_ value: String) {
        guard isPresented, !isSubmitting, value != newName else { return }
        newName = value
        addError = nil
    }

    public func add() {
        guard canAdd else { return }
        addError = nil
        save { store, occurredAt in
            do {
                _ = try await store.projects.create(name: store.newName, occurredAt: occurredAt)
                store.newName = ""
            } catch {
                store.addError = writeFailure(error).localizedDescription
            }
        }
    }

    public var canSaveRename: Bool {
        let desired = TaskNameEditingPolicy.normalized(changedName)
        return isPresented && !isSubmitting && !desired.isEmpty && desired != renamedProject?.name
    }

    /// Starts renaming `project`, which drops the draft of another rename.
    public func beginRename(_ project: ProjectItem) {
        guard isPresented, !isSubmitting else { return }
        renamedProject = project
        changedName = project.name
        renameError = nil
    }

    public func setChangedName(_ value: String) {
        guard isPresented, !isSubmitting, renamedProject != nil, value != changedName else { return }
        changedName = value
        renameError = nil
    }

    public func cancelRename() {
        guard !isSubmitting else { return }
        endRename()
    }

    public func saveRename() {
        guard canSaveRename, let renamedProject else { return }
        renameError = nil
        save { store, occurredAt in
            do {
                try await store.projects.rename(renamedProject, to: store.changedName, occurredAt: occurredAt)
                store.endRename()
            } catch {
                store.renameError = writeFailure(error).localizedDescription
            }
        }
    }

    private func endRename() {
        renamedProject = nil
        changedName = ""
        renameError = nil
    }

    private func save(_ write: @escaping @MainActor (ProjectManagementStore, _ occurredAt: String) async -> Void) {
        isSubmitting = true
        let occurredAt = formatTimestamp(clock.now)
        Task { [weak self] in
            guard let self else { return }
            await write(self, occurredAt)
            isSubmitting = false
            await reloadAfterWrite({})
        }
    }
}
