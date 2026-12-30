import Foundation
import Observation

/// Holds the worklog move dialog, searches its destination tasks and sends its request.
///
/// The sheet and the worklog menus read this store from the SwiftUI environment. Closing leaves the content in place,
/// because SwiftUI renders the sheet during its dismissal animation. `open` replaces it.
@Observable
public final class WorklogMoveStore {
    public private(set) var isPresented = false {
        didSet {
            gate.update(self, isShown: isPresented)
            if !isPresented { search.dropReplies() }
        }
    }
    public private(set) var original: WorklogItem?
    /// The task the worklog leaves, with its project.
    public private(set) var sourceTitle = ""
    public private(set) var isSubmitting = false
    private var writeError: String?

    private let search: WorklogDestinationSearch
    private let client: any TrackerClient
    private let catalog: TaskCatalogStore
    private let projects: ProjectStore
    private let gate: PresentationGate
    private let reloadAfterWrite: @MainActor () async -> Void

    init(
        client: any TrackerClient, catalog: TaskCatalogStore, projects: ProjectStore, groups: TaskGroupStore,
        tracking: TrackingStore, gate: PresentationGate, reloadAfterWrite: @escaping @MainActor () async -> Void
    ) {
        self.client = client
        search = WorklogDestinationSearch(client: client, catalog: catalog, projects: projects, groups: groups)
        self.catalog = catalog
        self.projects = projects
        self.gate = gate
        self.reloadAfterWrite = reloadAfterWrite
        // The loop ends at the first change after the store is released.
        Task { [weak self, tracking] in
            for await stopped in Observations({ tracking.lastStopped }) {
                guard let self else { return }
                if let stopped { acceptStopped(stopped) }
            }
        }
    }

    public var canEdit: Bool { isPresented && !isSubmitting }
    public var canSubmit: Bool { canEdit && !isSearching && selectedTaskID != nil }

    public var query: String { search.query }
    /// The matching destinations, below their projects' names while no query is typed.
    public var destinationGroups: [WorklogDestinationGroup] { search.groups }
    public var selectedTaskID: String? { search.selectedTaskID }
    public var isSearching: Bool { search.isSearching }
    /// The failure of the last write, or of the destination search.
    public var error: String? { writeError ?? search.error }

    /// Opens `worklog` with the times the move expects, as the history or the day overview shows it.
    public func open(worklog: WorklogItem) {
        guard gate.canPresent else { return }
        original = worklog
        sourceTitle = catalog.tasks.first { $0.id == worklog.taskId }.map(projects.title) ?? "Unknown task"
        search.reset()
        isPresented = true
        startSearch()
    }

    /// Takes over the end of the open worklog after this app stopped it, and keeps the search and the destination. The
    /// expected start stays the one the dialog opened with, so the server still refuses a start that changed elsewhere.
    func acceptStopped(_ worklog: WorklogItem) {
        guard isPresented, let original, original.id == worklog.id else { return }
        self.original = WorklogItem(id: original.id, taskId: original.taskId, start: original.start, end: worklog.end)
    }

    public func setQuery(_ value: String) {
        guard canEdit, let original else { return }
        if search.setQuery(value, sourceTaskID: original.taskId) { writeError = nil }
    }

    public func retryCandidates() {
        guard canEdit else { return }
        startSearch()
    }

    public func select(taskID: String) {
        guard canEdit, search.select(taskID: taskID) else { return }
        writeError = nil
    }

    public func moveSelection(by offset: Int) {
        guard canEdit, search.moveSelection(by: offset) else { return }
        writeError = nil
    }

    public func cancel() {
        guard !isSubmitting else { return }
        isPresented = false
    }

    public func submit() {
        guard canSubmit, let original, let selectedTaskID else { return }
        isSubmitting = true
        writeError = nil
        Task { [weak self] in
            guard let self else { return }
            do {
                _ = try await client.moveWorklog(expected: original, destinationTaskID: selectedTaskID)
                isPresented = false
            } catch {
                self.writeError = writeFailure(error).localizedDescription
            }
            isSubmitting = false
            await reloadAfterWrite()
        }
    }

    private func startSearch() {
        guard let original else { return }
        writeError = nil
        search.start(sourceTaskID: original.taskId)
    }
}
