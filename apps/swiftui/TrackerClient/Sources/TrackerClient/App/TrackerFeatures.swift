import Foundation

/// Creates the stores, `TrackerSync` and the dialog stores, and passes each one what it uses.
/// It holds them and has no methods: the app runtime and the test fixture read them from here.
public final class TrackerFeatures {
    /// Loads, refreshes and polls the stores, runs the connection change, reloads after dialog writes, and reports
    /// visibility, sleep and wake to the display clock.
    public let sync: TrackerSync
    /// Views and the menu bar read whether tracking can start or stop here.
    public let trackingAvailability: TrackingAvailability
    /// The toolbar's start and stop control.
    public let trackingPill: TrackingPill
    /// Views read the task list, its order, tab and selection here and change the order, tab and selection; the sync
    /// writes the task list too.
    public let taskCatalog: TaskCatalogStore
    /// Views read the selected task's worklog pages and the history panel's state here, retry and load older pages;
    /// the store loads the first page when the sync or a selection change asks it to.
    public let worklogHistory: WorklogHistoryStore
    /// Views read the connection settings and status here, connect and retry; the sync writes the settings and status.
    public let connection: ConnectionStore
    /// Views read the running worklog, the tracking error and the elapsed time here, start and stop tracking and
    /// dismiss the error; the sync hands in each loaded task list.
    public let tracking: TrackingStore
    /// Views read today's status and task totals here; the store loads them when the sync asks it to.
    public let dailyTotals: DailyTotalsStore
    /// Views read today's notes here, write and save drafts and copy the day; the store loads the notes itself.
    public let dailyNotes: DailyNotesStore
    /// The menu bar and Quick Track read what their copy actions copy here.
    let taskCopying: TaskCopying
    /// The menu bar reads the last tracked task and its copy values here, runs the status item's primary action and
    /// turns the menu bar clock on or off; the sync writes the task.
    public let menuBar: MenuBarStore
    /// The stores the menu bar observes.
    public let menuSources: TrackerMenuSources
    /// The Quick Track dialog.
    public let quickTrack: QuickTrackStore
    /// Views read the auto-pause preference and status here and turn the auto-pause on or off; the lifecycle
    /// observer reports screen lock events here.
    public let trackingAutomation: TrackingAutomationStore
    /// The task rename dialog.
    public let taskRename: TaskRenameStore
    /// The task archive dialog.
    public let taskArchiving: TaskArchivingStore
    /// The task creation dialog.
    public let taskCreation: TaskCreationStore
    /// The worklog deletion dialog.
    public let worklogDeletion: WorklogDeletionStore
    /// The worklog move dialog.
    public let worklogMove: WorklogMoveStore
    /// The bulk archive dialog.
    public let bulkTaskArchiving: BulkTaskArchivingStore
    /// The worklog correction dialog.
    public let worklogCorrection: WorklogCorrectionStore
    /// The worklog split dialog.
    public let worklogSplit: WorklogSplitStore
    /// The dialog stores and the tracking error claim this while their sheet or alert shows. The app reveals the
    /// tracker window from it.
    public let presentationGate = PresentationGate()

    public init(
        client: any TrackerClient, clock: any TrackerClock,
        scheduler: any TrackerScheduler, settings: any ConnectionSettingsRepository,
        trackingPreferences: any TrackingPreferencesRepository,
        lastTrackedTasks: (any LastTrackedTaskRepository)? = nil,
        taskOrder: (any TaskOrderRepository)? = nil,
        reports: (any ReportClient)? = nil, dailyNotes notesClient: (any DailyNotesClient)? = nil,
        calendar: Calendar = .autoupdatingCurrent
    ) {
        // Ticks while the app shows a running worklog's time. The stores and the sync that use it hold it.
        let displayClock = DisplayClock(scheduler: scheduler)
        taskCatalog = TaskCatalogStore(orderRepository: taskOrder)
        connection = ConnectionStore(settings: settings.load() ?? .local)
        worklogHistory = WorklogHistoryStore(client: client, catalog: taskCatalog, connection: connection)
        tracking = TrackingStore(
            client: client, clock: clock, connection: connection, catalog: taskCatalog, gate: presentationGate,
            displayClock: displayClock)
        dailyTotals = DailyTotalsStore(
            reports: reports, connection: connection, catalog: taskCatalog, tracking: tracking, clock: clock,
            scheduler: scheduler, displayClock: displayClock, calendar: calendar)
        trackingAutomation = TrackingAutomationStore(
            repository: trackingPreferences, client: client, clock: clock, tracking: tracking)
        trackingAvailability = TrackingAvailability(connection: connection, catalog: taskCatalog, tracking: tracking)
        trackingPill = TrackingPill(
            tracking: tracking, catalog: taskCatalog, connection: connection, availability: trackingAvailability)
        taskCopying = TaskCopying(catalog: taskCatalog, dailyTotals: dailyTotals, tracking: tracking)
        dailyNotes = DailyNotesStore(
            client: notesClient, clock: clock, catalog: taskCatalog, tracking: tracking, dailyTotals: dailyTotals,
            taskCopying: taskCopying, displayClock: displayClock)
        menuBar = MenuBarStore(
            repository: lastTrackedTasks, connection: connection, catalog: taskCatalog, tracking: tracking,
            taskCopying: taskCopying, automation: trackingAutomation, displayClock: displayClock)
        menuSources = TrackerMenuSources(
            catalog: taskCatalog, connection: connection, tracking: tracking, dailyTotals: dailyTotals,
            menuBar: menuBar, automation: trackingAutomation, availability: trackingAvailability)
        sync = TrackerSync(
            client: client, scheduler: scheduler, catalog: taskCatalog,
            history: worklogHistory, connection: connection, tracking: tracking, dailyTotals: dailyTotals,
            dailyNotes: dailyNotes, menuBar: menuBar, automation: trackingAutomation, settings: settings,
            displayClock: displayClock)
        // The history needs the catalog and the sync needs the history, so these closures are set once both exist.
        // The captures are weak because the history holds the catalog and the sync holds the history.
        taskCatalog.reloadHistory = { [weak worklogHistory] in worklogHistory?.reload() }
        // A failed page only needs the connection recovered.
        worklogHistory.recordReadFailure = { [weak sync] failure in sync?.recordReadFailure(failure) }
        // The sync holds the connection store, so these captures are weak too.
        connection.switchConnection = { [weak sync] settings in try await sync?.switchConnection(to: settings) }
        connection.refreshTaskList = { [weak sync] in sync?.refresh() }
        // A manual tracking request wins over a pending automatic resume. The auto-pause store holds the tracking
        // store, so this capture is weak.
        tracking.cancelAutoResume = { [weak trackingAutomation] in trackingAutomation?.cancel() }
        // The sync holds the tracking, auto-pause and daily totals stores, so these captures are weak too.
        tracking.reloadTaskList = { [weak sync] in await sync?.reloadTaskList() }
        trackingAutomation.reloadTaskList = { [weak sync] in await sync?.reloadTaskList() }
        dailyTotals.acceptReportedTaskList = { [weak sync] resources in sync?.acceptReportedTaskList(resources) }
        dailyTotals.recordReadFailure = { [weak sync] failure in sync?.recordReadFailure(failure) }
        dailyTotals.refreshTaskList = { [weak sync] in sync?.refresh() }
        // Showing a task leaves today's notes. The notes store reads the catalog, so the catalog gets a closure.
        taskCatalog.taskShown = { [weak dailyNotes] in dailyNotes?.closePage() }
        // A failed notes read only needs the connection recovered. The sync holds the notes store.
        dailyNotes.recordReadFailure = { [weak sync] failure in sync?.recordReadFailure(failure) }
        // The notes follow the day at midnight also while no worklog runs. The notes store reads the daily totals.
        dailyTotals.rolledOver = { [weak dailyNotes] in dailyNotes?.refresh() }
        quickTrack = QuickTrackStore(
            client: client, clock: clock,
            sources: QuickTrackSources(
                catalog: taskCatalog, connection: connection, tracking: tracking, dailyTotals: dailyTotals,
                automation: trackingAutomation, availability: trackingAvailability, dailyNotes: dailyNotes),
            taskCopying: taskCopying, tracking: tracking, dailyNotes: dailyNotes,
            reloadAfterWrite: sync.reloadAfterTaskWrite(then:))
        quickTrack.setVisible = sync.setQuickTrackVisible(_:)
        taskRename = TaskRenameStore(
            client: client, clock: clock, connection: connection, catalog: taskCatalog, gate: presentationGate,
            reloadAfterWrite: sync.reloadAfterTaskWrite(then:))
        taskArchiving = TaskArchivingStore(
            client: client, clock: clock, connection: connection, catalog: taskCatalog, tracking: tracking,
            gate: presentationGate, reloadAfterWrite: sync.reloadAfterTaskWrite(then:))
        taskCreation = TaskCreationStore(
            client: client, clock: clock, connection: connection, gate: presentationGate,
            showTask: taskCatalog.showTask(_:), reloadAfterWrite: sync.reloadAfterTaskWrite(then:))
        worklogDeletion = WorklogDeletionStore(
            client: client, connection: connection, catalog: taskCatalog, history: worklogHistory,
            gate: presentationGate, reloadAfterWrite: sync.reloadAfterWorklogWrite)
        worklogMove = WorklogMoveStore(
            client: client, connection: connection, catalog: taskCatalog, history: worklogHistory, tracking: tracking,
            gate: presentationGate, reloadAfterWrite: sync.reloadAfterWorklogWrite)
        bulkTaskArchiving = BulkTaskArchivingStore(
            client: client, clock: clock, connection: connection, gate: presentationGate,
            recordPreviewFailure: sync.recordReadFailure,
            reloadAfterWrite: sync.reloadAfterTaskWrite(then:))
        worklogCorrection = WorklogCorrectionStore(
            client: client, clock: clock, connection: connection, catalog: taskCatalog, history: worklogHistory,
            tracking: tracking, gate: presentationGate, reloadAfterWrite: sync.reloadAfterWorklogWrite)
        worklogSplit = WorklogSplitStore(
            client: client, clock: clock, connection: connection, catalog: taskCatalog, history: worklogHistory,
            tracking: tracking, gate: presentationGate, displayClock: displayClock,
            reloadAfterWrite: sync.reloadAfterWorklogWrite)
    }
}
