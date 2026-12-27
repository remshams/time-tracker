import Foundation
import Observation

/// Holds the shown task's worklog pages and the history panel's loading and error state.
///
/// Views read the properties, retry the shown task's first page and load older pages. The store observes the task
/// that `NavigationStore` shows and starts over when it changes: it drops the pages while the day overview or no task
/// shows, and loads the first page once when a task shows again. `TrackerSync` asks it to reload after a worklog write,
/// and `acceptTaskList` decides whether a task list that `TrackerSync` loaded reloads it. A reload keeps the older
/// pages that the user loaded. The store sends those page requests itself. Each property is assigned only when its
/// value changes, so an unchanged poll redraws nothing and loading another page leaves the "Load older" button alone
/// unless more pages appear or run out.
@Observable
public final class WorklogHistoryStore: ChangeGuardedStore {
    // The pages of the task the history holds. Until the observation catches up with a newly shown task, the
    // properties below report no rows and a loading history, so a frame never shows the previous task's rows.
    private var loadedWorklogs: [WorklogItem] = []
    private var loadedHasMore = false
    private var loading = false
    private var loadError: String?
    /// Whether the history holds the task that `NavigationStore` shows.
    private var holdsShownTask: Bool { taskID == navigation.shownTaskID }
    public var worklogs: [WorklogItem] { shown(loadedWorklogs, else: []) }
    public var hasMore: Bool { shown(loadedHasMore, else: false) }
    public var isLoading: Bool { shown(loading, else: navigation.shownTaskID != nil) }
    /// Why the last page request failed.
    public var error: String? { shown(loadError, else: nil) }
    /// Whether the last page request failed, so the panel offers to retry it.
    public var unavailable: Bool { error != nil }
    /// The history panel's message: the failed page request, or otherwise the connection failure, which tells the user
    /// why the list may be out of date.
    public var shownError: String? { error ?? connection.failure }
    // Only the page requests read the cursor and the requested task, so views don't observe them. A request for
    // another task sets the same values that the properties above report before it, so readers aren't notified twice.
    @ObservationIgnored private(set) var nextCursor: String?
    @ObservationIgnored private var taskID: String?
    /// When the last load of the first page started.
    @ObservationIgnored private var loadedAt: Date?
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

    /// Loads the shown task's worklogs again from the first page, with as many pages as it takes to show no fewer rows
    /// than before, or drops the pages while no task shows. The reply of an earlier page request is dropped.
    public func reload() {
        let shownTaskID = navigation.shownTaskID
        request(shownTaskID: shownTaskID)
        if let shownTaskID { loadFirstPages(taskID: shownTaskID) }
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
        set(\.loading, true)
        load(taskID: taskID, cursor: nextCursor)
    }

    /// Drops the previous connection's pages, cursor and errors. Called after the catalog cleared its selection, so no
    /// task shows and the history doesn't report a load that the observation would never send.
    func acceptConnection() { request(shownTaskID: nil) }

    func request(shownTaskID: String?) {
        pages.reset()
        if taskID != shownTaskID {
            set(\.loadedWorklogs, [])
            setCursor(nil)
        }
        taskID = shownTaskID
        set(\.loadError, nil)
        set(\.loading, shownTaskID != nil)
    }

    func fail(_ failure: Error) {
        set(\.loading, false)
        set(\.loadError, failure.localizedDescription)
    }

    func accept(_ page: HistoryPage, cursor: String?) {
        set(\.loading, false)
        set(\.loadedWorklogs, cursor == nil || page.reset ? page.worklogs : loadedWorklogs + page.worklogs)
        setCursor(page.nextCursor)
        set(\.loadError, nil)
    }

    /// Takes in a loaded task list. Reloads the history when `ReloadRule` says so; `historyMayHaveChanged` is what the
    /// catalog reports when the selected task's latest start or running worklog changed. The user didn't ask for this
    /// reload, so it doesn't show as loading, and the age limit waits for a page that is still loading, such as the
    /// older one the user asked for. A change of the shown task reloads through the observation instead.
    func acceptTaskList(historyMayHaveChanged: Bool, connectionWasStale: Bool) {
        guard let taskID, holdsShownTask else { return }
        if ReloadRule.reloads(
            changed: historyMayHaveChanged, connectionWasStale: connectionWasStale,
            loadedAt: loading ? nil : loadedAt, now: clock.now)
        {
            loadFirstPages(taskID: taskID)
        }
    }

    private func loadFirstPages(taskID: String) {
        loadedAt = clock.now
        load(taskID: taskID, cursor: nil)
    }

    /// Loads the page at `cursor`, or the first page without one. A first page replaces the rows, also when the tracker
    /// sends it instead of an older page because the history changed. The pages after it then follow until there are
    /// no fewer rows than before, or more after a request for an older page.
    private func load(taskID: String, cursor: String?) {
        let wantedRows = cursor == nil ? loadedWorklogs.count : loadedWorklogs.count + 1
        pages.start({ [client] in
            var page = try await client.history(taskID: taskID, cursor: cursor)
            while cursor == nil || page.reset, page.worklogs.count < wantedRows, let next = page.nextCursor {
                let older = try await client.history(taskID: taskID, cursor: next)
                page = HistoryPage(
                    worklogs: older.reset ? older.worklogs : page.worklogs + older.worklogs,
                    nextCursor: older.nextCursor, reset: page.reset || older.reset)
            }
            return page
        }) { [weak self] outcome in
            self?.receive(outcome, cursor: cursor)
        }
    }

    /// Takes in the reply of the current page request.
    func receive(_ outcome: Result<HistoryPage, any Error>, cursor: String?) {
        // A reply that arrives after another task showed, but before the observation reset the request, is dropped.
        // The history then forgets its task, so the observation reloads whichever task shows next, even when the user
        // went back to this one and the observation never saw the other.
        guard holdsShownTask else { return request(shownTaskID: nil) }
        switch outcome {
        case .success(let page):
            accept(page, cursor: cursor)
        case .failure(let failure):
            fail(failure)
            connection.recordReadFailure(failure)
        }
    }

    private struct GroupingKey: Equatable {
        let worklogs: [WorklogItem]
        let hasOlder: Bool
        let timeZone: TimeZone
        let minute: Int
    }

    /// The loaded value while the history holds the shown task, otherwise `hidden`. Both arguments are read every
    /// time, so a reader that saw `hidden` still observes the loaded value and redraws when the load finishes.
    private func shown<Value>(_ loaded: Value, else hidden: Value) -> Value { holdsShownTask ? loaded : hidden }

    private func setCursor(_ cursor: String?) {
        nextCursor = cursor
        set(\.loadedHasMore, cursor != nil)
    }
}

extension Result<WorklogDayGrouping, any Error> {
    /// Whether the running worklog's part ends at the next midnight, so the grouping can't tick past it.
    fileprivate var runsUntilMidnight: Bool {
        (try? get())?.days.contains { $0.segments.contains { $0.running && $0.endHour >= 24 } } ?? false
    }
}
