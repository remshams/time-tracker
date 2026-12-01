import Foundation
import Observation

/// Holds the worklog split dialog, searches the destination tasks of a moved half and sends the split.
///
/// The split time has minute precision and lies strictly between the worklog's start and its end, or the current time
/// while it runs. The store reads the current time on each `DisplayClock` tick, so a running worklog's preview and
/// validation follow the clock. The sheet and the worklog menus read this store from the SwiftUI environment. Closing
/// leaves the content in place, because SwiftUI renders the sheet during its dismissal animation. `open` replaces it.
@Observable
public final class WorklogSplitStore: ChangeGuardedStore {
    public private(set) var isPresented = false {
        didSet { gate.update(self, isShown: isPresented) }
    }
    public private(set) var original: WorklogItem?
    public private(set) var taskName = ""
    public private(set) var splitAt = Date(timeIntervalSince1970: 0)
    public private(set) var timezone = TimeZone.gmt
    /// Whether one half moves to another task. The destination search runs only then.
    public private(set) var movesHalf = false
    public private(set) var movedHalf = WorklogSplitHalf.later
    public private(set) var query = ""
    public private(set) var candidates: [WorklogMoveCandidate] = []
    public private(set) var selectedTaskID: String?
    public private(set) var isSearching = false
    public private(set) var searchError: String?
    public private(set) var isSubmitting = false
    public private(set) var error: String?
    /// The current time as the dialog last read it. It ends the running worklog in the preview and the validation.
    private var now = Date(timeIntervalSince1970: 0)
    private var revision = 0

    private let client: any TrackerClient
    private let clock: any TrackerClock
    private let connection: ConnectionStore
    private let catalog: TaskCatalogStore
    private let history: WorklogHistoryStore
    private let tracking: TrackingStore
    private let gate: PresentationGate
    private let reloadAfterWrite: @MainActor () async -> Void

    init(
        client: any TrackerClient, clock: any TrackerClock, connection: ConnectionStore, catalog: TaskCatalogStore,
        history: WorklogHistoryStore, tracking: TrackingStore, gate: PresentationGate, displayClock: DisplayClock,
        reloadAfterWrite: @escaping @MainActor () async -> Void
    ) {
        self.client = client
        self.clock = clock
        self.connection = connection
        self.catalog = catalog
        self.history = history
        self.tracking = tracking
        self.gate = gate
        self.reloadAfterWrite = reloadAfterWrite
        displayClock.onTick { [weak self] in self?.refreshNow() }
    }

    public var canOpen: Bool { connection.confirmed && !gate.isClaimed }
    public var canEdit: Bool { isPresented && !isSubmitting }

    /// A moved half needs a destination. A running search has no selection yet.
    public var canSubmit: Bool {
        canEdit && validationMessage == nil && (!movesHalf || selectedTaskID != nil)
    }

    /// Why the split time can't be used, or `nil` while it can.
    public var validationMessage: String? {
        guard let original, let start = parseTimestamp(original.start) else { return nil }
        let isRunning = original.end == nil
        let end = original.end ?? formatTimestamp(now)
        guard hasPositiveWorklogDuration(start: formatTimestamp(firstMinute(after: start)), end: end) else {
            return isRunning
                ? "No whole minute lies between the start and now yet."
                : "This worklog can't be split, because no whole minute lies between its start and end."
        }
        let split = formatTimestamp(splitAt)
        guard hasPositiveWorklogDuration(start: original.start, end: split) else {
            return "The split time must be after the start."
        }
        guard hasPositiveWorklogDuration(start: split, end: end) else {
            return isRunning ? "The split time must be before now." : "The split time must be before the end."
        }
        return nil
    }

    /// Both halves as the split would store them, or `nil` while the split time can't be used.
    public var preview: WorklogSplitPreview? {
        guard validationMessage == nil, let original, let start = parseTimestamp(original.start) else { return nil }
        let end = parseTimestamp(original.end)
        return WorklogSplitPreview(
            earlier: WorklogSplitHalfPreview(
                start: start, end: splitAt, seconds: wholeSeconds(splitAt.timeIntervalSince(start)),
                taskName: taskName(of: .earlier)),
            later: WorklogSplitHalfPreview(
                start: splitAt, end: end, seconds: wholeSeconds((end ?? now).timeIntervalSince(splitAt)),
                taskName: taskName(of: .later)))
    }

    public func open(worklogID: String, timezone: TimeZone = .current) {
        guard canOpen, let worklog = worklog(withID: worklogID),
            let start = parseTimestamp(worklog.start), worklog.end == nil || parseTimestamp(worklog.end) != nil
        else { return }
        original = worklog
        taskName = catalog.tasks.first { $0.id == worklog.taskId }?.name ?? "Unknown task"
        now = clock.now
        splitAt = defaultSplit(start: start, end: parseTimestamp(worklog.end))
        self.timezone = timezone
        movesHalf = false
        movedHalf = .later
        query = ""
        candidates = []
        selectedTaskID = nil
        isSearching = false
        searchError = nil
        error = nil
        isPresented = true
    }

    public func setSplitAt(_ value: Date) {
        guard canEdit else { return }
        splitAt = minute(value, .down)
        error = nil
        refreshNow()
    }

    /// Turning the move on searches the destinations anew with the kept query.
    public func setMovesHalf(_ value: Bool) {
        guard canEdit, value != movesHalf else { return }
        movesHalf = value
        error = nil
        if value { search() }
    }

    public func setMovedHalf(_ half: WorklogSplitHalf) {
        guard canEdit else { return }
        movedHalf = half
        error = nil
    }

    public func setQuery(_ value: String) {
        guard canEdit, value != query else { return }
        query = value
        error = nil
        search()
    }

    public func retryCandidates() {
        guard canEdit else { return }
        search()
    }

    public func select(taskID: String) {
        guard canEdit, !isSearching, candidates.contains(where: { $0.id == taskID }) else { return }
        selectedTaskID = taskID
        error = nil
    }

    public func moveSelection(by offset: Int) {
        guard canEdit, !isSearching, !candidates.isEmpty else { return }
        let index = candidates.firstIndex { $0.id == selectedTaskID } ?? 0
        select(taskID: candidates[min(max(index + offset, 0), candidates.count - 1)].id)
    }

    public func cancel() {
        guard !isSubmitting else { return }
        isPresented = false
    }

    public func submit() {
        // A running worklog's split time is checked against the time of the request.
        refreshNow()
        guard canSubmit, let original else { return }
        let split = formatTimestamp(splitAt)
        let move = requestedMove
        let occurredAt = formatTimestamp(now)
        isSubmitting = true
        error = nil
        Task { [weak self] in
            guard let self else { return }
            do {
                _ = try await client.splitWorklog(
                    expected: original, splitAt: split, move: move, occurredAt: occurredAt)
                isPresented = false
            } catch {
                self.error = writeFailure(error).localizedDescription
            }
            isSubmitting = false
            await reloadAfterWrite()
        }
    }

    private func refreshNow() {
        guard isPresented else { return }
        set(\.now, clock.now)
    }

    /// A completed worklog starts at its midpoint, rounded to the nearest minute, which lies inside whenever any whole
    /// minute does. A running worklog starts at the last whole minute before now, or at the first one after its start
    /// while none has passed.
    private func defaultSplit(start: Date, end: Date?) -> Date {
        guard let end else { return max(minute(now, .up).addingTimeInterval(-60), firstMinute(after: start)) }
        return minute(start.addingTimeInterval(end.timeIntervalSince(start) / 2), .toNearestOrAwayFromZero)
    }

    private func firstMinute(after date: Date) -> Date {
        minute(date, .down).addingTimeInterval(60)
    }

    private func minute(_ date: Date, _ rule: FloatingPointRoundingRule) -> Date {
        Date(timeIntervalSinceReferenceDate: (date.timeIntervalSinceReferenceDate / 60).rounded(rule) * 60)
    }

    private var requestedMove: WorklogSplitMove? {
        guard movesHalf, let selectedTaskID else { return nil }
        return WorklogSplitMove(half: movedHalf, destinationTaskID: selectedTaskID)
    }

    /// The task `half` belongs to after the split, or `nil` while it moves and no destination is selected.
    private func taskName(of half: WorklogSplitHalf) -> String? {
        guard movesHalf, half == movedHalf else { return taskName }
        return candidates.first { $0.id == selectedTaskID }?.name
    }

    /// Starts a new search revision. Results for older revisions are dropped.
    private func search() {
        guard let sourceTaskID = original?.taskId else { return }
        revision += 1
        selectedTaskID = nil
        searchError = nil
        isSearching = true
        Task { [weak self, revision, query] in
            guard let self else { return }
            do {
                let values = try await client.moveCandidates(sourceTaskID: sourceTaskID, query: query)
                acceptCandidates(values, revision: revision)
            } catch {
                failSearch(error, revision: revision)
            }
        }
    }

    private func acceptCandidates(_ values: [WorklogMoveCandidate], revision: Int) {
        guard isPresented, revision == self.revision else { return }
        candidates = values.filter { $0.id != original?.taskId }
        selectedTaskID = candidates.first?.id
        isSearching = false
    }

    private func failSearch(_ failure: Error, revision: Int) {
        guard isPresented, revision == self.revision else { return }
        candidates = []
        isSearching = false
        searchError = failure.localizedDescription
    }

    /// A worklog from the shown history, or the running one, which the history may not have loaded.
    private func worklog(withID id: String) -> WorklogItem? {
        history.worklogs.first { $0.id == id } ?? (tracking.active?.id == id ? tracking.active : nil)
    }
}

/// One half of a split as the dialog previews it.
public struct WorklogSplitHalfPreview: Equatable, Sendable {
    public let start: Date
    /// `nil` for the half that keeps running.
    public let end: Date?
    public let seconds: Int
    /// `nil` while the half moves and no destination is selected.
    public let taskName: String?

    public var duration: DurationText { DurationText(seconds: seconds) }
}

/// Both halves of a split as the dialog previews them.
public struct WorklogSplitPreview: Equatable, Sendable {
    public let earlier: WorklogSplitHalfPreview
    public let later: WorklogSplitHalfPreview
}
