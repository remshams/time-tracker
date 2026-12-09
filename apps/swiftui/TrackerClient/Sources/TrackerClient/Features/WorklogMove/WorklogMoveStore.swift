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
    public private(set) var sourceTaskName = ""
    public private(set) var isSubmitting = false
    private var writeError: String?

    private let search: WorklogDestinationSearch
    private let client: any TrackerClient
    private let connection: ConnectionStore
    private let catalog: TaskCatalogStore
    private let history: WorklogHistoryStore
    private let tracking: TrackingStore
    private let gate: PresentationGate
    private let reloadAfterWrite: @MainActor () async -> Void

    init(
        client: any TrackerClient, connection: ConnectionStore, catalog: TaskCatalogStore,
        history: WorklogHistoryStore, tracking: TrackingStore, gate: PresentationGate,
        reloadAfterWrite: @escaping @MainActor () async -> Void
    ) {
        self.client = client
        search = WorklogDestinationSearch(client: client)
        self.connection = connection
        self.catalog = catalog
        self.history = history
        self.tracking = tracking
        self.gate = gate
        self.reloadAfterWrite = reloadAfterWrite
    }

    public var canOpen: Bool { connection.confirmed && !gate.isClaimed }
    public var canEdit: Bool { isPresented && !isSubmitting }
    public var canSubmit: Bool { canEdit && !isSearching && selectedTaskID != nil }

    public var query: String { search.query }
    public var candidates: [WorklogMoveCandidate] { search.candidates }
    public var selectedTaskID: String? { search.selectedTaskID }
    public var isSearching: Bool { search.isSearching }
    /// The failure of the last write, or of the destination search.
    public var error: String? { writeError ?? search.error }

    /// Opens a worklog from the shown history, or the running one.
    public func open(worklogID: String) {
        guard let worklog = history.worklog(withID: worklogID, tracking: tracking) else { return }
        open(worklog: worklog)
    }

    /// Opens `worklog` with the times the move expects, such as a worklog the day overview shows.
    public func open(worklog: WorklogItem) {
        guard canOpen else { return }
        original = worklog
        sourceTaskName = catalog.tasks.first { $0.id == worklog.taskId }?.name ?? "Unknown task"
        search.reset()
        isPresented = true
        startSearch()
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
