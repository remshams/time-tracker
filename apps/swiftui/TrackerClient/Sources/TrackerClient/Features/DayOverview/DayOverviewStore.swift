import Foundation
import Observation

/// Holds the day overview: the last 7 local days from the Rust core, the selected day and the selected worklog.
///
/// Views read the properties, step through the days and select a worklog. The store loads the overview itself while
/// it is shown: when `NavigationStore` shows it, when the window becomes visible, when the selected day
/// changes, once a minute while a worklog runs, at midnight, and when `TrackerSync` reports a write or a change of the
/// running worklog. It observes the pane of `NavigationStore` and reads the running worklog from `TrackingStore`.
/// Each property is assigned only when its value changes, so a reload with the same days redraws nothing.
@Observable
public final class DayOverviewStore: ChangeGuardedStore {
    /// The last 7 days, oldest first, today last. Empty until the first reply.
    public private(set) var days: [DayOverviewDay] = []
    /// The day the timeline shows: today unless the user stepped to another day.
    public private(set) var selectedDay: DayOverviewDay?
    /// The worklog whose part on the selected day the user selected. Changing the day clears it.
    public private(set) var selectedWorklogID: String?
    public private(set) var canSelectPreviousDay = false
    public private(set) var canSelectNextDay = false
    public private(set) var isTodaySelected = true
    /// Whether the first reply for this connection is outstanding. A reload of an overview that needs a server update
    /// keeps showing that state instead.
    public private(set) var isLoading = false
    /// Whether the server is too old for the overview. The rest of the app keeps working.
    public private(set) var needsServerUpdate = false
    /// Why the last load failed. The days of an earlier reply stay.
    public private(set) var error: String?
    /// The overview's message: the failed load, or otherwise the connection failure, so that an overview that never
    /// loaded doesn't stay blank.
    public var shownError: String? { error ?? connection.failure }
    /// Counts how often the user opened the overview and its days then loaded. The days kept from an earlier opening
    /// can miss the latest worklogs, so the timeline takes its opening position again when this changes.
    public private(set) var answeredOpenings = 0
    /// Whether the user opened the overview and its days didn't load since. A failed load keeps it set.
    @ObservationIgnored private var awaitsOpeningReply = false
    /// The date the user stepped to, or `nil` for today, so that today moves forward at midnight.
    @ObservationIgnored private var pinnedDate: String?
    @ObservationIgnored private var awake = false
    @ObservationIgnored private var windowVisible = false
    @ObservationIgnored private var shown = false
    // The scheduler runs no callback after cancel(), so the callbacks need no staleness check.
    @ObservationIgnored private var minuteTimer: (any TrackerCancellation)?
    @ObservationIgnored private var midnightTimer: (any TrackerCancellation)?
    /// The local day the last load ran in. A task list that arrives on another day, after the clock or the time zone
    /// changed, loads again.
    @ObservationIgnored private var loadedDay: DateInterval?
    private let loads = LatestRequest()
    private let client: any TrackerClient
    private let clock: any TrackerClock
    private let scheduler: any TrackerScheduler
    /// The calendar and time zone the days are loaded in. `DayOverviewFormat` names them in it.
    let calendar: Calendar
    private let navigation: NavigationStore
    private let tracking: TrackingStore
    private let connection: ConnectionStore

    init(
        client: any TrackerClient, clock: any TrackerClock, scheduler: any TrackerScheduler, calendar: Calendar,
        navigation: NavigationStore, tracking: TrackingStore, connection: ConnectionStore
    ) {
        self.client = client
        self.clock = clock
        self.scheduler = scheduler
        self.calendar = calendar
        self.navigation = navigation
        self.tracking = tracking
        self.connection = connection
        // Loads when the user shows the overview and stops the timers when the user leaves it. `updateShown()` does
        // nothing while the overview stays shown or hidden. The loop ends at the first change after the store is
        // released.
        Task { [weak self, navigation] in
            for await _ in Observations({ navigation.showsDayOverview }) {
                guard let self else { return }
                awaitsOpeningReply = navigation.showsDayOverview
                updateShown()
            }
        }
    }

    isolated deinit {
        minuteTimer?.cancel()
        midnightTimer?.cancel()
    }

    /// Steps to the day before the selected one. Does nothing on the oldest day.
    public func selectPreviousDay() {
        guard let index = selectedIndex, index > 0 else { return }
        selectDay(days[index - 1].date)
    }

    /// Steps to the day after the selected one. Does nothing on today.
    public func selectNextDay() {
        guard let index = selectedIndex, index < days.count - 1 else { return }
        selectDay(days[index + 1].date)
    }

    /// Goes back to today.
    public func selectToday() {
        guard let today = days.last else { return }
        selectDay(today.date)
    }

    /// Selects the day with the local date `date`, such as "2026-12-09", and loads the overview again. Does nothing for
    /// a date outside the 7 days or for the selected day.
    public func selectDay(_ date: String) {
        guard date != selectedDay?.date, days.contains(where: { $0.date == date }) else { return }
        pinnedDate = date == days.last?.date ? nil : date
        updateSelection()
        load()
    }

    /// Selects the worklog `worklogID` on the selected day, or no worklog. Does nothing for a worklog that has no part
    /// on that day.
    public func selectWorklog(_ worklogID: String?) {
        guard worklogID == nil || selectedDay?.segments.contains(where: { $0.worklogId == worklogID }) == true else {
            return
        }
        set(\.selectedWorklogID, worklogID)
    }

    /// The selected worklog's part on the selected day. Its `worklog` carries the whole worklog's times, which the
    /// worklog dialogs open with.
    public var selectedSegment: DayOverviewSegment? {
        guard let selectedWorklogID else { return nil }
        return selectedDay?.segments.first { $0.worklogId == selectedWorklogID }
    }

    /// Selects the worklog `offset` places after the selected one on the selected day, in the timeline's order, and
    /// stops at the first and the last. Without a selection, a step forward selects the first worklog and a step back
    /// the last.
    public func selectAdjacentWorklog(by offset: Int) {
        guard let segments = selectedDay?.segments, !segments.isEmpty, offset != 0 else { return }
        let index =
            segments.firstIndex { $0.worklogId == selectedWorklogID }
            .map { min(segments.count - 1, max(0, $0 + offset)) } ?? (offset > 0 ? 0 : segments.count - 1)
        set(\.selectedWorklogID, segments[index].worklogId)
    }

    /// Loads the overview again while it is shown, for example after a worklog write or when the user checks again
    /// whether the server was updated. Both follow a confirmed connection, because the dialogs need one and the update
    /// request needs a reply.
    public func reload() { load() }

    /// Retries the failed overview. While the connection is stale, it asks for the task list instead: only a task list
    /// clears the connection failure that the overview shows, and its arrival reloads the shown overview.
    public func retry() {
        if connection.stale { connection.refresh() } else { load() }
    }

    /// Whether the Mac is awake and the sync has started. `TrackerSync` reports it.
    func setAwake(_ awake: Bool) {
        self.awake = awake
        updateShown()
    }

    /// Whether the main window is visible. `TrackerSync` reports it.
    func setWindowVisible(_ visible: Bool) {
        windowVisible = visible
        updateShown()
    }

    /// Takes in a loaded task list. Reloads the overview when the running worklog changed, when this task list ends a
    /// stale connection, or when the local day changed since the last load without the midnight timer, for example
    /// after a time zone change. The first task list after the start ends a stale connection. After a connection change,
    /// `acceptConnection()` already loaded when an earlier connection was confirmed; otherwise the connection is still
    /// stale and this task list loads. `TrackerSync` calls this after the tracking store took in the list.
    func acceptTaskList(runningChanged: Bool, connectionWasStale: Bool) {
        updateMinuteTimer()
        // A hidden overview doesn't load, so it drops a failed load's error that this task list may have ended.
        if connectionWasStale && !shown { set(\.error, nil) }
        let dayChanged =
            shown && loadedDay != nil && calendar.dateInterval(of: .day, for: clock.now) != loadedDay
        if dayChanged { scheduleMidnight() }
        if runningChanged || dayChanged || connectionWasStale { load() }
    }

    /// Drops the previous connection's days, errors and outstanding reply, goes back to today and loads the new
    /// connection's overview while it is shown and an earlier connection was confirmed. Before any connection was
    /// confirmed, the new connection's first task list loads it. `TrackerSync` calls this after the client switched to the new
    /// connection and before the connection's first task list.
    func acceptConnection() {
        loads.reset()
        pinnedDate = nil
        set(\.days, [])
        set(\.needsServerUpdate, false)
        set(\.error, nil)
        set(\.isLoading, false)
        updateSelection()
        load()
    }

    private var selectedIndex: Int? {
        guard let selectedDay else { return nil }
        return days.firstIndex { $0.date == selectedDay.date }
    }

    private func updateShown() {
        let nowShown = awake && windowVisible && navigation.showsDayOverview
        guard nowShown != shown else { return }
        shown = nowShown
        updateMinuteTimer()
        scheduleMidnight()
        load()
    }

    private func load() {
        guard shown, connection.confirmed else { return }
        loadedDay = calendar.dateInterval(of: .day, for: clock.now)
        if days.isEmpty && !needsServerUpdate { set(\.isLoading, true) }
        let timeZone = calendar.timeZone.identifier
        let now = formatTimestamp(clock.now)
        loads.start({ [client] in try await client.dayOverview(timeZone: timeZone, now: now) }) { [weak self] outcome in
            self?.accept(outcome)
        }
    }

    private func accept(_ outcome: Result<DayOverview, any Error>) {
        set(\.isLoading, false)
        switch outcome {
        case .success(let overview):
            set(\.needsServerUpdate, false)
            set(\.error, nil)
            set(\.days, overview.days)
            if awaitsOpeningReply {
                awaitsOpeningReply = false
                answeredOpenings += 1
            }
        case .failure(let failure) where (failure as? BridgeFailure)?.kind == BridgeFailure.serverUpdateRequired:
            set(\.needsServerUpdate, true)
            set(\.error, nil)
            set(\.days, [])
        case .failure(let failure):
            set(\.error, failure.localizedDescription)
            connection.recordReadFailure(failure)
        }
        updateSelection()
    }

    /// Resolves the selected day from the pinned date, clamped to the 7 days, and drops a selected worklog that has no
    /// part on it.
    private func updateSelection() {
        if let pinned = pinnedDate, !days.contains(where: { $0.date == pinned }) {
            // At midnight the oldest day drops out; a pinned day before the new oldest one moves to it.
            pinnedDate = days.first.flatMap { pinned < $0.date ? $0.date : nil }
        }
        // When the dates move back, such as after a time zone change, the pinned day can become today.
        if pinnedDate == days.last?.date { pinnedDate = nil }
        let day = pinnedDate.flatMap { pinned in days.first { $0.date == pinned } } ?? days.last
        if day?.date != selectedDay?.date { set(\.selectedWorklogID, nil) }
        set(\.selectedDay, day)
        if let worklogID = selectedWorklogID, day?.segments.contains(where: { $0.worklogId == worklogID }) != true {
            set(\.selectedWorklogID, nil)
        }
        let index = selectedIndex
        set(\.canSelectPreviousDay, index.map { $0 > 0 } ?? false)
        set(\.canSelectNextDay, index.map { $0 < days.count - 1 } ?? false)
        set(\.isTodaySelected, pinnedDate == nil)
    }

    /// Reloads once a minute while the overview is shown and a worklog runs.
    private func updateMinuteTimer() {
        if shown && tracking.active != nil {
            minuteTimer =
                minuteTimer
                ?? scheduler.schedule(after: 60, repeating: true, tolerance: 5) { [weak self] in self?.load() }
        } else {
            minuteTimer?.cancel()
            minuteTimer = nil
        }
    }

    /// Reloads at the next local midnight while the overview is shown, so that today moves forward. The days
    /// themselves come from the reply.
    private func scheduleMidnight() {
        midnightTimer?.cancel()
        midnightTimer = nil
        guard shown, let day = calendar.dateInterval(of: .day, for: clock.now) else { return }
        midnightTimer = scheduler.schedule(
            after: max(0.001, day.end.timeIntervalSince(clock.now)), repeating: false, tolerance: 0
        ) { [weak self] in
            guard let self else { return }
            scheduleMidnight()
            load()
        }
    }
}
