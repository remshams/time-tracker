import Foundation

/// Keeps the stores in step with the tracker: the first load, refreshes, polling, window and menu visibility,
/// sleep and wake, the connection change, and the reloads after dialog writes, the day overview's included.
///
/// `TrackerFeatures` creates the stores and passes them in. The stores' closures call the package-internal methods
/// below, for example to switch the connection, reload the task list or react to a failed connection. Each store
/// keeps its own observed values current; the sync reports visibility, sleep and wake to the `DisplayClock` that
/// drives the values derived from the clock.
///
/// Views don't read it. The app delegate starts it from `TrackerFeatures`, and the menu bar and lifecycle classes get
/// it through `init`; all of them only call its methods.
public final class TrackerSync {
    private let client: any TrackerClient
    private let reports: (any ReportClient)?
    /// Drops a report, and the task list that came with it, that a connection change superseded.
    private let reportRequests = LatestRequest()
    private let scheduler: any TrackerScheduler
    private let catalog: TaskCatalogStore
    private let groups: TaskGroupStore
    private let projects: ProjectStore
    private let history: WorklogHistoryStore
    private let dayOverview: DayOverviewStore
    private let connection: ConnectionStore
    private let tracking: TrackingStore
    private let dailyTotals: DailyTotalsStore
    private let menuBar: MenuBarStore
    private let automation: TrackingAutomationStore
    private let settingsRepository: any ConnectionSettingsRepository
    private let displayClock: DisplayClock
    private var pollTimer: (any TrackerCancellation)?
    // The scheduler runs no callback after cancel(), so the poll callback needs no staleness check.
    private var started = false
    // One poll at a time: no poll is scheduled while a refresh is waiting.
    private var refreshing = false
    // Failed polls of this outage since the last refresh somebody asked for or the last loaded task list. Each one
    // lengthens the wait for the next poll. Other failed requests don't count, so clicks in an outage can't delay the
    // recovery.
    private var unansweredPolls = 0
    private var sleeping = false
    private var windowVisible = false
    private var menuOpen = false
    private var quickTrackOpen = false
    private var uiVisible: Bool { windowVisible || menuOpen || quickTrackOpen }

    init(
        client: any TrackerClient, reports: (any ReportClient)?, scheduler: any TrackerScheduler,
        catalog: TaskCatalogStore, groups: TaskGroupStore, projects: ProjectStore, history: WorklogHistoryStore,
        dayOverview: DayOverviewStore,
        connection: ConnectionStore, tracking: TrackingStore, dailyTotals: DailyTotalsStore, menuBar: MenuBarStore,
        automation: TrackingAutomationStore, settings: any ConnectionSettingsRepository, displayClock: DisplayClock
    ) {
        self.client = client
        self.reports = reports
        self.scheduler = scheduler
        self.catalog = catalog
        self.groups = groups
        self.projects = projects
        self.history = history
        self.dayOverview = dayOverview
        self.connection = connection
        self.tracking = tracking
        self.dailyTotals = dailyTotals
        self.menuBar = menuBar
        self.automation = automation
        settingsRepository = settings
        self.displayClock = displayClock
    }

    isolated deinit {
        pollTimer?.cancel()
    }

    public func start() {
        guard !started else { return }
        started = true
        dailyTotals.start()
        displayClock.setAwake(true)
        dayOverview.setAwake(true)
        refreshing = true
        let settings = connection.settings
        Task { [weak self] in
            guard let self else { return }
            do {
                acceptTaskList(try await client.openConfigured(settings))
                await loadTaskListWithTotals()
            } catch {
                connection.recordFailure(error)
            }
            finishRefresh()
        }
    }

    public func setWindowVisible(_ visible: Bool) {
        let previouslyVisible = uiVisible
        windowVisible = visible
        dayOverview.setWindowVisible(visible)
        visibilityChanged(previouslyVisible: previouslyVisible)
    }

    public func setMenuVisible(_ visible: Bool) {
        let previouslyVisible = uiVisible
        menuOpen = visible
        visibilityChanged(previouslyVisible: previouslyVisible)
    }

    /// Reports whether the Quick Track dialog shows. It counts as visible UI like the window and the menu, and it shows
    /// tracking errors itself.
    func setQuickTrackVisible(_ visible: Bool) {
        let previouslyVisible = uiVisible
        quickTrackOpen = visible
        tracking.setQuickTrackOpen(visible)
        visibilityChanged(previouslyVisible: previouslyVisible)
    }

    public func sleep() {
        guard started else { return }
        sleeping = true
        cancelPolling()
        displayClock.setAwake(false)
        dayOverview.setAwake(false)
        dailyTotals.sleep()
    }

    public func wake() {
        guard started else { return }
        sleeping = false
        tracking.resetElapsedAnchor()
        dailyTotals.wake()
        displayClock.setAwake(true)
        dayOverview.setAwake(true)
        refresh()
    }

    /// Reloads the task list now unless the sync hasn't started, sleeps or already refreshes, and starts the backoff of
    /// the polls over. Opening the UI, waking, `ConnectionStore.refresh()` and `DailyTotalsStore` at midnight call it.
    func refresh() {
        unansweredPolls = 0
        startRefresh()
    }

    private func poll() {
        unansweredPolls += 1
        startRefresh()
    }

    private func startRefresh() {
        guard started, !sleeping, !refreshing else { return }
        refreshing = true
        cancelPolling()
        Task { [weak self] in
            guard let self else { return }
            await reloadTaskList()
            finishRefresh()
        }
    }

    /// Opens `settings`, which are already normalized, resets the stores for them, saves them and loads their task
    /// list and today's totals. Throws when the tracker rejects the settings. `ConnectionStore.connect(_:)` calls it
    /// while it marks the change as running.
    func switchConnection(to settings: ConnectionSettings) async throws {
        finishConnection(try await client.connect(settings), settings: settings)
        await loadTaskListWithTotals()
    }

    /// Reloads the task list and, with a report client, today's totals.
    func reloadTaskList() async {
        if reports == nil || !connection.confirmed || connection.stale {
            do {
                acceptTaskList(try await client.refreshTaskList(settings: connection.settings))
            } catch {
                connection.recordFailure(error)
                return
            }
        }
        await loadTaskListWithTotals()
    }

    /// Requests the task list together with today's report. `DailyTotalsStore` takes in the report or the failure
    /// first, then all stores take in the task list of a valid report. Does nothing without a report client.
    private func loadTaskListWithTotals() async {
        guard let reports, let requested = dailyTotals.begin() else { return }
        let settings = connection.settings
        guard
            let outcome = await reportRequests.run({
                try await reports.refreshTaskListWithTotals(
                    settings: settings, start: requested.start, end: requested.end, now: requested.now)
            }),
            let taskList = dailyTotals.finish(outcome, requested: requested)
        else { return }
        acceptTaskList(taskList)
    }

    /// Reloads the task list and the day overview, which shows task names, then runs `then`, which changes only the
    /// tab, the selection or the history.
    func reloadAfterTaskWrite(then: () -> Void = {}) async {
        await reloadTaskList()
        dayOverview.reload()
        then()
    }

    /// Reloads the task list, then the history and the day overview.
    func reloadAfterWorklogWrite() async {
        await reloadTaskList()
        history.reload()
        dayOverview.reload()
    }

    /// Hands a loaded task list to all stores.
    private func acceptTaskList(_ resources: TaskListResources) {
        let connectionWasStale = connection.stale
        connection.acceptTaskList()
        let previousActive = tracking.active
        automation.acceptTaskList(active: resources.active)
        tracking.acceptTaskList(active: resources.active)
        projects.acceptTaskList(projects: resources.projects)
        menuBar.acceptTaskList(resources, settings: connection.settings)
        let historyMayHaveChanged = catalog.acceptTaskList(
            resources.tasks, previousActive: previousActive, active: tracking.active)
        dailyTotals.acceptTaskList()
        history.acceptTaskList(historyMayHaveChanged: historyMayHaveChanged, connectionWasStale: connectionWasStale)
        dayOverview.acceptTaskList(
            runningChanged: previousActive != tracking.active, connectionWasStale: connectionWasStale)
        // The reload after a write can end an outage too. The poll may then be far away, or cancelled by a mismatch.
        if connectionWasStale {
            unansweredPolls = 0
            schedulePolling()
        }
    }

    /// Marks today's totals as cached, whichever request noticed the failure, and makes sure that a poll follows, which
    /// recovers the connection. A poll that already waits keeps its time. An incompatible server cancels it.
    /// `ConnectionStore` calls it.
    func connectionFailed() {
        dailyTotals.connectionFailed()
        if pollTimer == nil || connection.protocolBlocked { schedulePolling() }
    }

    /// Schedules the next task list poll, with a backoff that grows with each unanswered poll. Does nothing
    /// before the start, while the Mac sleeps, while a refresh runs or while an incompatible server blocks polling.
    private func schedulePolling() {
        cancelPolling()
        guard started, !sleeping, !refreshing, !connection.protocolBlocked else { return }
        if !connection.stale { unansweredPolls = 0 }
        let interval = TrackerPollingPolicy.interval(visible: uiVisible, unansweredPolls: unansweredPolls)
        pollTimer = scheduler.schedule(after: interval, repeating: false, tolerance: min(5, interval * 0.2)) {
            [weak self] in
            self?.poll()
        }
    }

    private func finishConnection(_ resources: TaskListResources, settings: ConnectionSettings) {
        automation.acceptConnection()
        connection.acceptConnection(settings)
        reportRequests.reset()
        dailyTotals.acceptConnection()
        settingsRepository.save(settings)
        catalog.acceptConnection()
        groups.acceptConnection()
        history.acceptConnection()
        dayOverview.acceptConnection()
        tracking.acceptConnection()
        acceptTaskList(resources)
    }

    private func finishRefresh() {
        refreshing = false
        schedulePolling()
    }

    private func cancelPolling() {
        pollTimer?.cancel()
        pollTimer = nil
    }

    private func visibilityChanged(previouslyVisible: Bool) {
        displayClock.setVisible(uiVisible)
        if uiVisible && !previouslyVisible {
            refresh()
        } else if uiVisible != previouslyVisible {
            schedulePolling()
        }
    }
}
