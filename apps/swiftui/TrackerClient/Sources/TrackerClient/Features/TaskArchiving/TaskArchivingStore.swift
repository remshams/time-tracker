import Foundation
import Observation

public enum TaskArchivingAction: Equatable, Sendable {
    case archive
    case unarchive
}

/// Holds the task archive dialog and sends archive and unarchive requests.
///
/// The sheet, the context menus and the toolbar read this store from the SwiftUI environment. Unarchiving sends its
/// request without showing the dialog, only a failure presents it, and success expands the task's project in the
/// sidebar. Closing leaves the content in place, because SwiftUI renders the sheet during its dismissal animation. The
/// next action replaces it.
@Observable
public final class TaskArchivingStore {
    public private(set) var isPresented = false {
        didSet { gate.update(self, isShown: isPresented) }
    }
    public private(set) var taskName = ""
    public private(set) var action = TaskArchivingAction.archive
    public private(set) var isSubmitting = false
    public private(set) var error: String?
    public private(set) var taskID = ""

    private let client: any TrackerClient
    private let clock: any TrackerClock
    private let catalog: TaskCatalogStore
    private let groups: TaskGroupStore
    private let tracking: TrackingStore
    private let gate: PresentationGate
    private let reloadAfterWrite: @MainActor (_ then: () -> Void) async -> Void

    init(
        client: any TrackerClient, clock: any TrackerClock, catalog: TaskCatalogStore,
        groups: TaskGroupStore, tracking: TrackingStore, gate: PresentationGate,
        reloadAfterWrite: @escaping @MainActor (_ then: () -> Void) async -> Void
    ) {
        self.client = client
        self.clock = clock
        self.catalog = catalog
        self.groups = groups
        self.tracking = tracking
        self.gate = gate
        self.reloadAfterWrite = reloadAfterWrite
    }

    public var canSubmit: Bool { isPresented && !isSubmitting }

    public func canArchive(taskID: String) -> Bool {
        task(withID: taskID).map(canArchive) ?? false
    }

    public func canUnarchive(taskID: String) -> Bool {
        canBegin && task(withID: taskID)?.archived == true
    }

    /// Opens `task` with the name the archive expects, as the sidebar or the task header shows it.
    public func openArchive(task: TaskItem) {
        guard canArchive(task) else { return }
        capture(task, action: .archive)
        isPresented = true
    }

    public func unarchive(taskID: String) {
        guard canUnarchive(taskID: taskID), let task = task(withID: taskID) else { return }
        capture(task, action: .unarchive)
        send()
    }

    public func cancel() {
        guard !isSubmitting else { return }
        isPresented = false
    }

    public func submit() {
        guard canSubmit else { return }
        send()
    }

    private var canBegin: Bool { gate.canPresent && !isSubmitting }

    private func canArchive(_ task: TaskItem) -> Bool {
        canBegin && tracking.active?.taskId != task.id && !task.archived
    }

    private func task(withID id: String) -> TaskItem? { catalog.tasks.first { $0.id == id } }

    private func capture(_ task: TaskItem, action: TaskArchivingAction) {
        taskID = task.id
        taskName = task.name
        self.action = action
        error = nil
    }

    private func send() {
        isSubmitting = true
        error = nil
        let occurredAt = formatTimestamp(clock.now)
        // The dialog can open for another task during the reload, so the reload's follow-up reads these copies.
        let taskID = self.taskID
        let action = self.action
        Task { [weak self] in
            guard let self else { return }
            do {
                switch action {
                case .archive:
                    _ = try await client.archiveTask(taskID: taskID, expectedName: taskName, occurredAt: occurredAt)
                case .unarchive:
                    _ = try await client.unarchiveTask(taskID: taskID, occurredAt: occurredAt)
                }
                isPresented = false
                isSubmitting = false
                await reloadAfterWrite {
                    guard action == .unarchive else { return }
                    self.catalog.rememberRestoredTask(taskID)
                    if let restored = self.task(withID: taskID) { self.groups.expand(projectID: restored.projectId) }
                }
            } catch {
                // An unarchive starts without the dialog, so its failure presents it.
                isPresented = true
                isSubmitting = false
                self.error = writeFailure(error).localizedDescription
                await reloadAfterWrite({})
            }
        }
    }
}
