import Foundation
import Observation

/// The destination search of a dialog that moves worklog time: the query, the matching tasks and the selection.
///
/// The dialog's store owns one instance and decides when the dialog accepts edits. A search runs per revision, and
/// results for older revisions are dropped. Every call that starts a search passes `source`, which names the task the
/// worklog leaves, or is `nil` while the dialog isn't shown. It is read again when the results arrive, so results for
/// a closed dialog are dropped and the source task never appears among its own destinations.
@Observable
final class WorklogDestinationSearch {
    private(set) var query = ""
    private(set) var candidates: [WorklogMoveCandidate] = []
    private(set) var selectedTaskID: String?
    private(set) var isSearching = false
    /// Why the last search failed, or `nil` while it hasn't.
    private(set) var error: String?
    private var revision = 0

    private let client: any TrackerClient

    init(client: any TrackerClient) {
        self.client = client
    }

    /// Clears the search and drops the results of every search still running.
    func reset() {
        revision += 1
        query = ""
        candidates = []
        selectedTaskID = nil
        isSearching = false
        error = nil
    }

    /// Whether `value` replaced the query and started a search.
    func setQuery(_ value: String, source: @escaping @MainActor () -> String?) -> Bool {
        guard value != query else { return false }
        query = value
        start(source: source)
        return true
    }

    /// Starts a new search revision. Results for older revisions are dropped.
    func start(source: @escaping @MainActor () -> String?) {
        guard let sourceTaskID = source() else { return }
        revision += 1
        selectedTaskID = nil
        error = nil
        isSearching = true
        Task { [weak self, revision, query] in
            guard let self else { return }
            do {
                let values = try await client.moveCandidates(sourceTaskID: sourceTaskID, query: query)
                accept(values, revision: revision, source: source)
            } catch {
                fail(error, revision: revision, source: source)
            }
        }
    }

    /// Whether `taskID` became the selection. A running search has no selection yet.
    func select(taskID: String) -> Bool {
        guard !isSearching, candidates.contains(where: { $0.id == taskID }) else { return false }
        selectedTaskID = taskID
        return true
    }

    /// Whether the selection moved. Without a selection, the first candidate moves by `offset` from the start.
    func moveSelection(by offset: Int) -> Bool {
        guard !isSearching, !candidates.isEmpty else { return false }
        let index = candidates.firstIndex { $0.id == selectedTaskID } ?? 0
        return select(taskID: candidates[min(max(index + offset, 0), candidates.count - 1)].id)
    }

    private func accept(
        _ values: [WorklogMoveCandidate], revision: Int, source: @MainActor () -> String?
    ) {
        guard let sourceTaskID = source(), revision == self.revision else { return }
        candidates = values.filter { $0.id != sourceTaskID }
        selectedTaskID = candidates.first?.id
        isSearching = false
    }

    private func fail(_ failure: Error, revision: Int, source: @MainActor () -> String?) {
        guard source() != nil, revision == self.revision else { return }
        candidates = []
        isSearching = false
        error = failure.localizedDescription
    }
}
