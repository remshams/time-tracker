import Foundation
import Observation

/// The destination search of a dialog that moves worklog time: the query, the matching tasks and the selection.
///
/// The dialog's store owns one instance and decides when the dialog accepts edits. Every call that starts a search
/// passes `sourceTaskID`, the task the worklog leaves, which never appears among its own destinations. A newer search
/// and `dropReplies`, which the store calls when the dialog closes, drop the reply of a running search.
@Observable
final class WorklogDestinationSearch {
    private(set) var query = ""
    private(set) var candidates: [WorklogMoveCandidate] = []
    private(set) var selectedTaskID: String?
    private(set) var isSearching = false
    /// Why the last search failed, or `nil` while it hasn't.
    private(set) var error: String?
    private let searches = LatestRequest()

    private let client: any TrackerClient

    init(client: any TrackerClient) {
        self.client = client
    }

    /// Clears the search. A dialog opens only while closed, and closing already dropped the running search's reply.
    func reset() {
        query = ""
        candidates = []
        selectedTaskID = nil
        isSearching = false
        error = nil
    }

    /// Drops the reply of a running search and keeps the content, which a closing sheet still shows.
    func dropReplies() {
        searches.reset()
    }

    /// Whether `value` replaced the query and started a search.
    func setQuery(_ value: String, sourceTaskID: String) -> Bool {
        guard value != query else { return false }
        query = value
        start(sourceTaskID: sourceTaskID)
        return true
    }

    /// Searches the destinations for the current query.
    func start(sourceTaskID: String) {
        selectedTaskID = nil
        error = nil
        isSearching = true
        let query = query
        searches.start({ [client] in try await client.moveCandidates(sourceTaskID: sourceTaskID, query: query) }) {
            [weak self] outcome in self?.finish(outcome, sourceTaskID: sourceTaskID)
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

    private func finish(_ outcome: Result<[WorklogMoveCandidate], any Error>, sourceTaskID: String) {
        isSearching = false
        switch outcome {
        case .success(let values):
            candidates = values.filter { $0.id != sourceTaskID }
            selectedTaskID = candidates.first?.id
        case .failure(let failure):
            candidates = []
            error = failure.localizedDescription
        }
    }
}
