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
        didSet {
            gate.update(self, isShown: isPresented)
            if !isPresented { search.dropReplies() }
        }
    }
    public private(set) var original: WorklogItem?
    /// The worklog's task with its project.
    public private(set) var taskTitle = ""
    public private(set) var splitAt = Date(timeIntervalSince1970: 0)
    public private(set) var timezone = TimeZone.gmt
    /// Whether one half moves to another task. The destination search runs only then.
    public private(set) var movesHalf = false
    public private(set) var movedHalf = WorklogSplitHalf.later
    public private(set) var isSubmitting = false
    public private(set) var error: String?
    /// The current time as the dialog last read it. It ends the running worklog in the preview and the validation.
    private var now = Date(timeIntervalSince1970: 0)

    private let search: WorklogDestinationSearch
    private let client: any TrackerClient
    private let clock: any TrackerClock
    private let catalog: TaskCatalogStore
    private let projects: ProjectStore
    private let gate: PresentationGate
    private let reloadAfterWrite: @MainActor () async -> Void

    init(
        client: any TrackerClient, clock: any TrackerClock, catalog: TaskCatalogStore, projects: ProjectStore,
        groups: TaskGroupStore, tracking: TrackingStore, gate: PresentationGate, displayClock: DisplayClock,
        reloadAfterWrite: @escaping @MainActor () async -> Void
    ) {
        self.client = client
        search = WorklogDestinationSearch(client: client, catalog: catalog, projects: projects, groups: groups)
        self.clock = clock
        self.catalog = catalog
        self.projects = projects
        self.gate = gate
        self.reloadAfterWrite = reloadAfterWrite
        displayClock.onTick { [weak self] in self?.refreshNow() }
        // The loop ends at the first change after the store is released.
        Task { [weak self, tracking] in
            for await stopped in Observations({ tracking.lastStopped }) {
                guard let self else { return }
                if let stopped { acceptStopped(stopped) }
            }
        }
    }

    public var query: String { search.query }
    /// The matching destinations, below their projects' names while no query is typed.
    public var destinationGroups: [WorklogDestinationGroup] { search.groups }
    public var selectedTaskID: String? { search.selectedTaskID }
    public var isSearching: Bool { search.isSearching }
    public var searchError: String? { search.error }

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
                taskTitle: taskTitle(of: .earlier)),
            later: WorklogSplitHalfPreview(
                start: splitAt, end: end, seconds: wholeSeconds((end ?? now).timeIntervalSince(splitAt)),
                taskTitle: taskTitle(of: .later)))
    }

    /// Opens `worklog` with the times the split expects, as the history or the day overview shows it.
    public func open(worklog: WorklogItem, timezone: TimeZone = .current) {
        guard gate.canPresent, let start = parseTimestamp(worklog.start),
            worklog.end == nil || parseTimestamp(worklog.end) != nil
        else { return }
        original = worklog
        taskTitle = catalog.tasks.first { $0.id == worklog.taskId }.map(projects.title) ?? "Unknown task"
        now = clock.now
        splitAt = defaultSplit(start: start, end: parseTimestamp(worklog.end))
        self.timezone = timezone
        movesHalf = false
        movedHalf = .later
        search.reset()
        error = nil
        isPresented = true
    }

    /// Takes over the end of the open worklog after this app stopped it, and keeps the chosen split time. The expected
    /// start stays the one the dialog opened with, so the server still refuses a start that changed elsewhere.
    func acceptStopped(_ worklog: WorklogItem) {
        guard isPresented, let original, original.id == worklog.id else { return }
        self.original = WorklogItem(
            id: original.id, taskId: original.taskId, start: original.start, end: worklog.end)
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
        if value, let original { search.start(sourceTaskID: original.taskId) }
    }

    public func setMovedHalf(_ half: WorklogSplitHalf) {
        guard canEdit else { return }
        movedHalf = half
        error = nil
    }

    public func setQuery(_ value: String) {
        guard canEdit, movesHalf, let original, search.setQuery(value, sourceTaskID: original.taskId) else { return }
        error = nil
    }

    public func retryCandidates() {
        guard canEdit, movesHalf, let original else { return }
        error = nil
        search.start(sourceTaskID: original.taskId)
    }

    public func select(taskID: String) {
        guard canEdit, movesHalf, search.select(taskID: taskID) else { return }
        error = nil
    }

    public func moveSelection(by offset: Int) {
        guard canEdit, movesHalf, search.moveSelection(by: offset) else { return }
        error = nil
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

    /// The title of `half`'s task after the split, or `nil` while it moves and no destination is selected.
    private func taskTitle(of half: WorklogSplitHalf) -> String? {
        guard movesHalf, half == movedHalf else { return taskTitle }
        return catalog.tasks.first { $0.id == selectedTaskID }.map(projects.title)
    }
}

/// One half of a split as the dialog previews it.
public struct WorklogSplitHalfPreview: Equatable, Sendable {
    public let start: Date
    /// `nil` for the half that keeps running.
    public let end: Date?
    public let seconds: Int
    /// The half's task with its project, or `nil` while the half moves and no destination is selected.
    public let taskTitle: String?

    public var duration: DurationText { DurationText(seconds: seconds) }
}

/// Both halves of a split as the dialog previews them.
public struct WorklogSplitPreview: Equatable, Sendable {
    public let earlier: WorklogSplitHalfPreview
    public let later: WorklogSplitHalfPreview
}
