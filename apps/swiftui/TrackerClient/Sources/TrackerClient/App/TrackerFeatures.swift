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
    /// Views read the task list, its order, tab and each tab's selection here and change the order and tab; the sync
    /// writes the task list too.
    public let taskCatalog: TaskCatalogStore
    /// Views and the dialog stores read the projects here, and the dialog stores create and rename them; the sync
    /// writes them with the task list.
    public let projects: ProjectStore
    /// The sidebar reads the tasks grouped by project here, collapses and expands the groups and shows only one of them.
    /// The navigation, the move, the archiving, Quick Track and the tracking make sure that a task they show, move,
    /// restore, create or start isn't hidden by that filter.
    public let taskGroups: TaskGroupStore
    /// Views read what the detail pane shows here and show the day overview, a task or several selected ones.
    public let navigation: NavigationStore
    /// Views read the shown task's worklog pages and the history panel's state here, retry and load older pages;
    /// the store loads the first page when a task shows and when the sync asks it to.
    public let worklogHistory: WorklogHistoryStore
    /// Views read the overview's days, the selected day and the selected worklog here and step through the days; the
    /// store loads the overview while the navigation shows it and the window is visible.
    public let dayOverview: DayOverviewStore
    /// Views read the connection settings and status here, connect and retry; the sync writes the settings and status.
    public let connection: ConnectionStore
    /// Views read the running worklog, the tracking error and the elapsed time here, start and stop tracking and
    /// dismiss the error; the sync hands in each loaded task list.
    public let tracking: TrackingStore
    /// Views read today's status and task totals here; the sync loads them with the task list.
    public let dailyTotals: DailyTotalsStore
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
    /// Moves tasks to another project from the menus and by dragging, and the New project dialog.
    public let taskMove: TaskMoveStore
    /// The Projects dialog.
    public let projectManagement: ProjectManagementStore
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
    /// Views and the dialog stores read whether a dialog can open here. The dialog stores and the tracking and move
    /// errors claim it while their sheet or alert shows, and the app reveals the tracker window from it.
    public let presentationGate: PresentationGate

    public init(
        client: any TrackerClient, rules: any WorklogRules, clock: any TrackerClock,
        scheduler: any TrackerScheduler, settings: any ConnectionSettingsRepository,
        trackingPreferences: any TrackingPreferencesRepository,
        lastTrackedTasks: (any LastTrackedTaskRepository)? = nil,
        taskOrder: (any TaskOrderRepository)? = nil,
        collapsedGroups: (any CollapsedGroupsRepository)? = nil,
        defaultProject: (any DefaultProjectRepository)? = nil,
        switchTimeInterval: (any SwitchTimeIntervalRepository)? = nil,
        reports: (any ReportClient)? = nil, calendar: Calendar = .autoupdatingCurrent
    ) {
        // Ticks while the app shows a running worklog's time. The stores and the sync that use it hold it.
        let displayClock = DisplayClock(scheduler: scheduler)
        taskCatalog = TaskCatalogStore(orderRepository: taskOrder)
        projects = ProjectStore(client: client, defaultProjectRepository: defaultProject)
        taskGroups = TaskGroupStore(catalog: taskCatalog, projects: projects, repository: collapsedGroups)
        navigation = NavigationStore(catalog: taskCatalog, groups: taskGroups)
        connection = ConnectionStore(settings: settings.load() ?? .local)
        presentationGate = PresentationGate(connection: connection)
        worklogHistory = WorklogHistoryStore(
            client: client, rules: rules, clock: clock, navigation: navigation, connection: connection)
        tracking = TrackingStore(
            client: client, clock: clock, connection: connection, catalog: taskCatalog, groups: taskGroups,
            gate: presentationGate, displayClock: displayClock)
        dayOverview = DayOverviewStore(
            client: client, clock: clock, calendar: calendar, navigation: navigation, connection: connection)
        dailyTotals = DailyTotalsStore(
            rules: rules, connection: connection, catalog: taskCatalog, tracking: tracking, clock: clock,
            scheduler: scheduler, displayClock: displayClock, calendar: calendar)
        trackingAutomation = TrackingAutomationStore(
            repository: trackingPreferences, client: client, clock: clock, tracking: tracking)
        trackingAvailability = TrackingAvailability(connection: connection, catalog: taskCatalog, tracking: tracking)
        trackingPill = TrackingPill(
            tracking: tracking, catalog: taskCatalog, projects: projects, navigation: navigation,
            connection: connection, availability: trackingAvailability)
        taskCopying = TaskCopying(catalog: taskCatalog, dailyTotals: dailyTotals, tracking: tracking)
        menuBar = MenuBarStore(
            repository: lastTrackedTasks, connection: connection, catalog: taskCatalog, tracking: tracking,
            taskCopying: taskCopying, automation: trackingAutomation, displayClock: displayClock)
        menuSources = TrackerMenuSources(
            catalog: taskCatalog, projects: projects, connection: connection, tracking: tracking,
            dailyTotals: dailyTotals, menuBar: menuBar, automation: trackingAutomation,
            availability: trackingAvailability)
        sync = TrackerSync(
            client: client, reports: reports, scheduler: scheduler, catalog: taskCatalog, projects: projects,
            history: worklogHistory, dayOverview: dayOverview, connection: connection, tracking: tracking,
            dailyTotals: dailyTotals, menuBar: menuBar, automation: trackingAutomation, settings: settings,
            displayClock: displayClock)
        // The sync holds the connection store, so these captures are weak too.
        connection.switchConnection = { [weak sync] settings in try await sync?.switchConnection(to: settings) }
        connection.refreshTaskList = { [weak sync] in sync?.refresh() }
        connection.connectionFailed = { [weak sync] in sync?.connectionFailed() }
        // A manual tracking request wins over a pending automatic resume. The auto-pause store holds the tracking
        // store, so this capture is weak.
        tracking.cancelAutoResume = { [weak trackingAutomation] in trackingAutomation?.cancel() }
        // The sync holds the tracking, auto-pause and daily totals stores, so these captures are weak too.
        tracking.reloadTaskList = { [weak sync] in await sync?.reloadTaskList() }
        trackingAutomation.reloadTaskList = { [weak sync] in await sync?.reloadTaskList() }
        dailyTotals.refreshTaskList = { [weak sync] in sync?.refresh() }
        quickTrack = QuickTrackStore(
            client: client, rules: rules, clock: clock, calendar: calendar,
            sources: QuickTrackSources(
                catalog: taskCatalog, projects: projects, groups: taskGroups, connection: connection,
                tracking: tracking, dailyTotals: dailyTotals, automation: trackingAutomation,
                availability: trackingAvailability),
            taskCopying: taskCopying, tracking: tracking, projects: projects, groups: taskGroups,
            switchTimeIntervalRepository: switchTimeInterval,
            reloadAfterWrite: sync.reloadAfterTaskWrite(then:))
        quickTrack.setVisible = sync.setQuickTrackVisible(_:)
        taskRename = TaskRenameStore(
            client: client, clock: clock, gate: presentationGate,
            reloadAfterWrite: sync.reloadAfterTaskWrite(then:))
        taskArchiving = TaskArchivingStore(
            client: client, clock: clock, catalog: taskCatalog, groups: taskGroups, tracking: tracking,
            gate: presentationGate, reloadAfterWrite: sync.reloadAfterTaskWrite(then:))
        taskCreation = TaskCreationStore(
            client: client, clock: clock, projects: projects, groups: taskGroups, gate: presentationGate,
            showTask: navigation.show(_:), reloadAfterWrite: sync.reloadAfterTaskWrite(then:))
        taskMove = TaskMoveStore(
            client: client, clock: clock, catalog: taskCatalog, projects: projects, groups: taskGroups,
            gate: presentationGate, reloadAfterWrite: sync.reloadAfterTaskWrite(then:))
        projectManagement = ProjectManagementStore(
            clock: clock, projects: projects, catalog: taskCatalog, gate: presentationGate,
            reloadAfterWrite: sync.reloadAfterTaskWrite(then:))
        worklogDeletion = WorklogDeletionStore(
            client: client, catalog: taskCatalog, gate: presentationGate,
            reloadAfterWrite: sync.reloadAfterWorklogWrite)
        worklogMove = WorklogMoveStore(
            client: client, catalog: taskCatalog, projects: projects, groups: taskGroups, tracking: tracking,
            gate: presentationGate, reloadAfterWrite: sync.reloadAfterWorklogWrite)
        bulkTaskArchiving = BulkTaskArchivingStore(
            client: client, clock: clock, connection: connection, gate: presentationGate,
            reloadAfterWrite: sync.reloadAfterTaskWrite(then:))
        worklogCorrection = WorklogCorrectionStore(
            client: client, rules: rules, clock: clock, catalog: taskCatalog, tracking: tracking,
            gate: presentationGate, reloadAfterWrite: sync.reloadAfterWorklogWrite)
        worklogSplit = WorklogSplitStore(
            client: client, clock: clock, catalog: taskCatalog, projects: projects, groups: taskGroups,
            tracking: tracking, gate: presentationGate, displayClock: displayClock,
            reloadAfterWrite: sync.reloadAfterWorklogWrite)
    }
}
