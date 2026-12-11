import Foundation
import Observation

/// Holds the selected task's worklog pages and the history panel's loading and error state.
///
/// Views read the properties, retry the selected task's first page and load older pages. The store observes the task
/// that `NavigationStore` shows and starts over when it changes: it drops the pages while the day overview or no task
/// shows, and loads the first page once when a task shows again. `TrackerSync` asks it to reload after a worklog write,
/// and `acceptTaskList` decides whether a task list that `TrackerSync` loaded reloads it. The store sends those page
/// requests itself. Each property is assigned only when its value changes, so an unchanged poll redraws nothing and
/// loading another page leaves the "Load older" button alone unless more pages appear or run out.
@Observable
public final class WorklogHistoryStore: ChangeGuardedStore {
    public private(set) var worklogs: [WorklogItem] = []
    public private(set) var hasMore = false
    public private(set) var isLoading = false
    /// Why the last page request failed.
    public private(set) var error: String?
    /// Whether the last page request failed, so the panel offers to retry it.
    public var unavailable: Bool { error != nil }
    /// The history panel's message: the failed page request, or otherwise the connection failure, which tells the user
    /// why the list may be out of date.
    public var shownError: String? { error ?? connection.failure }
    // Only the page requests read the cursor and the requested task, so views don't observe them.
    @ObservationIgnored private(set) var nextCursor: String?
    @ObservationIgnored private var taskID: String?
    private let pages = LatestRequest()
    // The last grouping and what it was asked for, so a redraw in the same minute doesn't cross the bridge again.
    @ObservationIgnored private var grouped: (key: GroupingKey, result: Result<WorklogDayGrouping, any Error>)?
    private let client: any TrackerClient
    private let rules: any WorklogRules
    private let clock: any TrackerClock
    private let navigation: NavigationStore
    private let connection: ConnectionStore

    init(
        client: any TrackerClient, rules: any WorklogRules, clock: any TrackerClock, navigation: NavigationStore,
        connection: ConnectionStore
    ) {
        self.client = client
        self.rules = rules
        self.clock = clock
        self.navigation = navigation
        self.connection = connection
        // A task list that `TrackerSync` took in may have reloaded the shown task already, so a change reloads only
        // when the history holds another task. The loop ends at the first change after the store is released.
        Task { [weak self, navigation] in
            for await shownTaskID in Observations({ navigation.shownTaskID }) {
                guard let self else { return }
                if shownTaskID != taskID { reload() }
            }
        }
    }

    /// The loaded worklogs grouped into local days of `timeZone` by the Rust core. A running worklog ends at
    /// `runningEnd`, or now while its elapsed time is unknown. The store asks the core again only when the worklogs,
    /// whether older ones exist, the time zone or the minute changed; between two groupings the running row ticks on
    /// its own (ADR 0049). A grouping at midnight itself is asked for again, because its running part ends there and
    /// the next second belongs to a part on the new day.
    func dayGrouping(runningEnd: Date?, timeZone: TimeZone) -> Result<WorklogDayGrouping, any Error> {
        let now = runningEnd ?? clock.now
        let key = GroupingKey(
            worklogs: worklogs, hasOlder: hasMore, timeZone: timeZone,
            minute: Int((now.timeIntervalSince1970 / 60).rounded(.down)))
        if let grouped, grouped.key == key, !grouped.result.runsUntilMidnight { return grouped.result }
        let result = Result {
            try WorklogDayGrouping.group(worklogs, hasOlder: hasMore, timeZone: timeZone, now: now, rules: rules)
        }
        grouped = (key, result)
        return result
    }

    /// Starts over with the shown task's first page, or drops the pages while no task shows. The reply of an earlier
    /// page request is dropped.
    public func reload() {
        let selectedTaskID = navigation.shownTaskID
        request(selectedTaskID: selectedTaskID)
        guard let selectedTaskID else { return }
        load(taskID: selectedTaskID, cursor: nil)
    }

    /// Retries the failed history. While the connection is stale, it asks for the task list instead: only a task list
    /// clears the connection failure that the panel shows, and its arrival reloads the failed history.
    public func retry() {
        if connection.stale { connection.refresh() } else { reload() }
    }

    /// Requests the page after the loaded ones. Does nothing while the connection is stale, a page is loading or none
    /// is left.
    public func loadOlder() {
        guard !connection.stale, !isLoading, let taskID, let nextCursor else { return }
        load(taskID: taskID, cursor: nextCursor)
    }

    /// Drops the previous connection's pages, cursor and errors.
    func acceptConnection() { request(selectedTaskID: nil) }

    func request(selectedTaskID: String?) {
        pages.reset()
        if taskID != selectedTaskID {
            set(\.worklogs, [])
            setCursor(nil)
        }
        taskID = selectedTaskID
        set(\.error, nil)
        set(\.isLoading, selectedTaskID != nil)
    }

    func beginLoading() {
        set(\.isLoading, true)
    }

    func fail(_ failure: Error) {
        set(\.isLoading, false)
        set(\.error, failure.localizedDescription)
    }

    func accept(_ page: HistoryPage, cursor: String?) {
        set(\.isLoading, false)
        set(\.worklogs, cursor == nil || page.reset ? page.worklogs : worklogs + page.worklogs)
        setCursor(page.nextCursor)
        set(\.error, nil)
    }

    /// Takes in a loaded task list while a task shows. Reloads the history when `historyMayHaveChanged`, which the
    /// catalog reports when the selected task's latest start or running worklog changed. When this task list ends a
    /// stale connection, also reloads the history if its last page request failed, for whatever reason. A change of
    /// the shown task reloads through the observation instead.
    func acceptTaskList(historyMayHaveChanged: Bool, connectionWasStale: Bool) {
        guard navigation.shownTaskID != nil else { return }
        if historyMayHaveChanged || (connectionWasStale && unavailable) { reload() }
    }

    private func load(taskID: String, cursor: String?) {
        beginLoading()
        pages.start({ [client] in try await client.history(taskID: taskID, cursor: cursor) }) { [weak self] outcome in
            guard let self else { return }
            switch outcome {
            case .success(let page):
                accept(page, cursor: cursor)
            case .failure(let failure):
                fail(failure)
                connection.recordReadFailure(failure)
            }
        }
    }

    private struct GroupingKey: Equatable {
        let worklogs: [WorklogItem]
        let hasOlder: Bool
        let timeZone: TimeZone
        let minute: Int
    }

    private func setCursor(_ cursor: String?) {
        nextCursor = cursor
        set(\.hasMore, cursor != nil)
    }
}

extension Result<WorklogDayGrouping, any Error> {
    /// Whether the running worklog's part ends at the next midnight, so the grouping can't tick past it.
    fileprivate var runsUntilMidnight: Bool {
        (try? get())?.days.contains { $0.segments.contains { $0.running && $0.endHour >= 24 } } ?? false
    }
}
