import XCTest
@testable import TrackerClient

@MainActor
final class MemoryLastTrackedTasks: LastTrackedTaskRepository {
    var tasks: [String: LastTrackedTask] = [:]
    var writes: [LastTrackedTask] = []

    func load(for settings: ConnectionSettings) -> LastTrackedTask? { tasks[settings.trackingIdentityKey] }
    func save(_ task: LastTrackedTask, for settings: ConnectionSettings) {
        tasks[settings.trackingIdentityKey] = task
        writes.append(task)
    }
    /// Saves a task that was recorded from a list without starts.
    func save(taskID: String, for settings: ConnectionSettings) {
        save(LastTrackedTask(taskID: taskID, latestStarts: [:]), for: settings)
    }
}

final class StatusItemTests: XCTestCase {
    @MainActor
    func testColorsUseStableTaskIDsAndSharedIndicators() {
        XCTAssertEqual(TaskColor.forTaskID("task-one").name, "deep mint")
        XCTAssertEqual(TaskColor.forTaskID("task-two").name, "deep azure")
        XCTAssertEqual(TaskColor.forTaskID("").name, "pale mint")
        XCTAssertEqual(TaskColor.forTaskID("task-one"), TaskIndicator(taskID: "task-one", isRunning: false).color)
        XCTAssertTrue(TaskIndicator(taskID: "task-one", isRunning: true).isRunning)
        XCTAssertFalse(TaskIndicator(taskID: "task-one", isRunning: false).isRunning)
        XCTAssertFalse(TaskIndicator(taskID: "task-one", isRunning: true, isStale: true).isRunning)
        XCTAssertNil(TaskIndicator(taskID: nil, isRunning: false).color)
    }

    @MainActor
    func testColorsSpanTwelveHuesInTwoTones() {
        let colors = (0..<24).map(TaskColor.init(index:))
        XCTAssertEqual(Set(colors).count, 24)
        XCTAssertEqual(colors[0].name, "pale red")
        XCTAssertEqual(colors[11].name, "pale pink")
        XCTAssertEqual(colors[12].name, "deep red")
        XCTAssertEqual(colors[23].name, "deep pink")
    }

    /// One task ID for each of the 24 entries, with its color on a dark and a light appearance. tt-desktop's
    /// TaskColorTests holds the same table, so a task has one color in both apps.
    static let sharedVectors: [(taskID: String, name: String, dark: String, light: String)] = [
        ("task-3", "pale red", "#ff9e96", "#d46660"),
        ("task-20", "pale orange", "#ffaa66", "#cb7229"),
        ("task-18", "pale yellow", "#eebc4a", "#b38400"),
        ("task-31", "pale lime", "#c1cf5c", "#8a9513"),
        ("task-7", "pale green", "#87dc8a", "#4ea253"),
        ("task-24", "pale mint", "#3fe1bf", "#00a787"),
        ("task-21", "pale cyan", "#00ddef", "#00a3b4"),
        ("task-35", "pale azure", "#58d2ff", "#0098d4"),
        ("task-30", "pale blue", "#98c2ff", "#6288e1"),
        ("task-0", "pale violet", "#cbb1ff", "#9379d7"),
        ("task-25", "pale magenta", "#f2a3f6", "#b66cbb"),
        ("task-22", "pale pink", "#ff9cc9", "#cc6490"),
        ("task-34", "deep red", "#e2726b", "#a43b38"),
        ("task-4", "deep orange", "#d97e38", "#9d4700"),
        ("task-1", "deep yellow", "#c09000", "#875a00"),
        ("task-26", "deep lime", "#96a228", "#626b00"),
        ("task-23", "deep green", "#5bae5f", "#1e7729"),
        ("task-8", "deep mint", "#00b393", "#007b5f"),
        ("task-5", "deep cyan", "#00b0c1", "#007789"),
        ("task-2", "deep azure", "#16a4e2", "#006da6"),
        ("task-27", "deep blue", "#6d95ee", "#3b5eb2"),
        ("task-19", "deep violet", "#9f85e5", "#6a4fa9"),
        ("task-9", "deep magenta", "#c378c7", "#8a428e"),
        ("task-6", "deep pink", "#da709d", "#9d3a67"),
    ]

    @MainActor
    func testColorsMatchTtDesktopInBothAppearances() {
        for vector in Self.sharedVectors {
            let color = TaskColor.forTaskID(vector.taskID)
            XCTAssertEqual(color.name, vector.name)
            assertHex(color, dark: vector.dark, light: vector.light)
        }
    }

    @MainActor
    func testSRGBEncodingClampsAndUsesTheLinearSegmentNearBlack() {
        XCTAssertEqual(TaskColor.encoded(2), 1)
        XCTAssertEqual(TaskColor.encoded(-0.5), 0)
        XCTAssertEqual(TaskColor.encoded(0.001), 0.012_92, accuracy: 1e-9)
        XCTAssertEqual(TaskColor.encoded(0.5), 0.735_356_983, accuracy: 1e-6)
    }

    @MainActor
    private func assertHex(
        _ color: TaskColor, dark: String, light: String, file: StaticString = #filePath, line: UInt = #line
    ) {
        for (isDark, expected) in [(true, dark), (false, light)] {
            let rgb = color.rgb(darkAppearance: isDark)
            let channels = [rgb.red, rgb.green, rgb.blue].map { Int(($0 * 255).rounded()) }
            let value = Int(expected.dropFirst(), radix: 16) ?? -1
            let expectedChannels = [value >> 16 & 0xff, value >> 8 & 0xff, value & 0xff]
            for (actual, wanted) in zip(channels, expectedChannels) {
                XCTAssertLessThanOrEqual(abs(actual - wanted), 1, "\(color.name) \(expected)", file: file, line: line)
            }
        }
    }

    @MainActor
    func testIdentityKeySeparatesLocalAndServersAndTrimsWhitespace() {
        XCTAssertEqual(ConnectionSettings.local.trackingIdentityKey, "local")
        let padded = ConnectionSettings(mode: .server, serverURL: "  http://example.test:8765/ \n")
        XCTAssertEqual(padded.trackingIdentityKey, "server:http://example.test:8765/")
        XCTAssertNotEqual(padded.trackingIdentityKey, serverSettings.trackingIdentityKey)
    }

    @MainActor
    func testStateRemembersOnlyConfirmedActiveAndDoesNotRewriteUnchangedIdentity() {
        let repository = MemoryLastTrackedTasks()
        let state = MenuBarStore(repository: repository, settings: .local)
        XCTAssertNil(state.lastTrackedTaskID)
        state.acceptTaskList(TaskListResources(tasks: [firstTask], active: activeWorklog), settings: .local)
        XCTAssertEqual(state.lastTrackedTaskID, firstTask.id)
        XCTAssertEqual(repository.writes.count, 1)
        state.acceptTaskList(TaskListResources(tasks: [firstTask], active: nil), settings: .local)
        XCTAssertEqual(state.lastTrackedTaskID, firstTask.id)
        XCTAssertEqual(repository.writes.count, 1)
    }

    @MainActor
    func testStoreNotifiesMenuReadersOnlyWhenTheLastTaskChanges() async {
        let store = MenuBarStore(repository: nil, settings: .local)
        let probe = ObservationProbe { _ = store.lastTrackedTaskID }
        store.acceptTaskList(TaskListResources(tasks: [firstTask], active: activeWorklog), settings: .local)
        XCTAssertTrue(probe.consume())
        store.acceptTaskList(TaskListResources(tasks: [firstTask], active: activeWorklog), settings: .local)
        XCTAssertFalse(probe.consume(), "An unchanged task list must not redraw the menu bar.")
        store.acceptTaskList(emptyTaskListResources, settings: serverSettings)
        XCTAssertTrue(probe.consume())
        XCTAssertNil(store.lastTrackedTaskID)
    }

    @MainActor
    func testIdleStartupInfersLatestValidStartAndBreaksDateTiesByID() {
        let repository = MemoryLastTrackedTasks()
        let state = MenuBarStore(repository: repository, settings: .local)
        let earlier = TaskItem(id: "a", name: "Earlier", archived: false, latestStart: "2024-12-30T12:00:00.000Z")
        let latest = TaskItem(id: "latest", name: "Latest", archived: true, latestStart: "2024-12-31T12:00:00.000Z")
        let tied = TaskItem(id: "aaa", name: "Tied", archived: false, latestStart: latest.latestStart)
        let invalid = TaskItem(id: "invalid", name: "Invalid", archived: false, latestStart: "invalid")
        state.acceptTaskList(
            TaskListResources(tasks: [earlier, latest, tied, invalid, firstTask], active: nil), settings: .local)
        XCTAssertEqual(state.lastTrackedTaskID, tied.id)
        XCTAssertEqual(repository.writes.last?.taskID, tied.id)
    }

    @MainActor
    func testNewerCompletedServerTrackingUpdatesRememberedIdentityBetweenPolls() {
        let repository = MemoryLastTrackedTasks()
        repository.save(taskID: firstTask.id, for: serverSettings)
        let state = MenuBarStore(repository: repository, settings: serverSettings)
        let previous = TaskItem(
            id: firstTask.id, name: firstTask.name, archived: false,
            latestStart: "2024-12-30T12:00:00.000Z")
        let newer = TaskItem(
            id: secondTask.id, name: secondTask.name, archived: false,
            latestStart: "2024-12-31T12:00:00.000Z")
        state.acceptTaskList(TaskListResources(tasks: [previous, newer], active: nil), settings: serverSettings)
        XCTAssertEqual(state.lastTrackedTaskID, secondTask.id)
        XCTAssertEqual(repository.load(for: serverSettings)?.taskID, secondTask.id)
        let tied = TaskItem(id: "aaa", name: "Tied", archived: false, latestStart: newer.latestStart)
        state.acceptTaskList(TaskListResources(tasks: [previous, newer, tied], active: nil), settings: serverSettings)
        XCTAssertEqual(state.lastTrackedTaskID, secondTask.id, "Equal timestamps must not replace a known last task.")
        state.acceptTaskList(TaskListResources(tasks: [previous, tied], active: nil), settings: serverSettings)
        XCTAssertEqual(
            state.lastTrackedTaskID, secondTask.id, "Deleted last tasks keep their identity for the menu fallback.")
    }

    @MainActor
    func testConfirmedDatedTaskSupersedesRememberedTaskWithoutDate() {
        let state = MenuBarStore(repository: nil, settings: .local)
        state.acceptTaskList(TaskListResources(tasks: [firstTask], active: activeWorklog), settings: .local)
        let newer = TaskItem(
            id: secondTask.id, name: secondTask.name, archived: false,
            latestStart: "2024-12-31T12:00:00.000Z")
        state.acceptTaskList(TaskListResources(tasks: [firstTask, newer], active: nil), settings: .local)
        XCTAssertEqual(state.lastTrackedTaskID, secondTask.id)
    }

    @MainActor
    func testStoppedTaskStaysLastTrackedAlthoughAnotherOneHasALaterStart() {
        func task(_ item: TaskItem, _ time: String) -> TaskItem {
            TaskItem(id: item.id, name: item.name, archived: false, latestStart: "2024-12-31T\(time):00.000Z")
        }
        let repository = MemoryLastTrackedTasks()
        let state = MenuBarStore(repository: repository, settings: .local)
        let other = task(secondTask, "10:00")
        let stopped = [task(firstTask, "06:00"), other]
        state.acceptTaskList(TaskListResources(tasks: stopped, active: activeWorklog), settings: .local)
        state.acceptTaskList(TaskListResources(tasks: stopped, active: nil), settings: .local)
        XCTAssertEqual(state.lastTrackedTaskID, firstTask.id)

        let movedBack = [task(firstTask, "05:00"), other]
        state.acceptTaskList(TaskListResources(tasks: movedBack, active: nil), settings: .local)
        XCTAssertEqual(state.lastTrackedTaskID, firstTask.id, "A correction after the stop tracks nothing new.")

        let shortened = [task(firstTask, "05:00"), task(secondTask, "09:00")]
        state.acceptTaskList(TaskListResources(tasks: shortened, active: nil), settings: .local)
        XCTAssertEqual(state.lastTrackedTaskID, firstTask.id, "An earlier start is no new tracking.")

        let restarted = MenuBarStore(repository: repository, settings: .local)
        restarted.acceptTaskList(TaskListResources(tasks: shortened, active: nil), settings: .local)
        XCTAssertEqual(restarted.lastTrackedTaskID, firstTask.id, "A restart of the app tracks nothing.")

        let tracked = [task(firstTask, "05:00"), task(secondTask, "11:00")]
        restarted.acceptTaskList(TaskListResources(tasks: tracked, active: nil), settings: .local)
        XCTAssertEqual(restarted.lastTrackedTaskID, secondTask.id, "Another client tracked this task meanwhile.")
    }

    @MainActor
    func testConnectionIsolationWorksWithoutRepositoryAndAcrossRestarts() {
        let repository = MemoryLastTrackedTasks()
        for persistence in [nil, repository] as [(any LastTrackedTaskRepository)?] {
            let state = MenuBarStore(repository: persistence, settings: .local)
            state.acceptTaskList(TaskListResources(tasks: [firstTask], active: activeWorklog), settings: .local)
            state.acceptTaskList(emptyTaskListResources, settings: serverSettings)
            XCTAssertNil(state.lastTrackedTaskID)
            let remoteActive = WorklogItem(id: "remote", taskId: secondTask.id, start: activeWorklog.start, end: nil)
            state.acceptTaskList(TaskListResources(tasks: [secondTask], active: remoteActive), settings: serverSettings)
            state.acceptTaskList(TaskListResources(tasks: [firstTask], active: nil), settings: .local)
            XCTAssertEqual(state.lastTrackedTaskID, firstTask.id)
        }
        XCTAssertEqual(MenuBarStore(repository: repository, settings: .local).lastTrackedTaskID, firstTask.id)
        XCTAssertEqual(MenuBarStore(repository: repository, settings: serverSettings).lastTrackedTaskID, secondTask.id)
    }

    @MainActor
    func testLeftClickStopsThenRestartsLastTaskAndDoesNotDoubleSubmit() async throws {
        let repository = MemoryLastTrackedTasks()
        let fixture = Fixture(lastTrackedTasks: repository)
        defer { fixture.cleanup() }
        try await fixture.start(TaskListResources(tasks: [firstTask, secondTask], active: activeWorklog))
        XCTAssertEqual(fixture.features.menuBar.menuPrimaryAction, .stop(worklogID: activeWorklog.id))
        XCTAssertEqual(fixture.features.menuBar.performMenuPrimaryAction(), .stop(worklogID: activeWorklog.id))
        XCTAssertEqual(fixture.features.menuBar.performMenuPrimaryAction(), .disabled)
        let stop = try await fixture.client.next()
        XCTAssertEqual(stop.operation, .stop(worklog: activeWorklog.id, at: "2025-01-01T00:00:00.000Z"))
        stop.succeed(TaskListResources(tasks: [firstTask, secondTask], active: nil))
        let stoppedHistory = try await fixture.client.next()
        stoppedHistory.succeed(emptyPage)
        try await fixture.settled()
        fixture.features.navigation.showTask(id: secondTask.id)
        let selectionHistory = try await fixture.client.next()
        selectionHistory.succeed(emptyPage)
        try await fixture.settled()
        XCTAssertEqual(fixture.features.menuBar.performMenuPrimaryAction(), .start(taskID: firstTask.id))
        let start = try await fixture.client.next()
        XCTAssertEqual(start.operation, .start(task: firstTask.id, expected: nil, at: "2025-01-01T00:00:00.000Z"))
        start.succeed(TaskListResources(tasks: [firstTask, secondTask], active: activeWorklog))
        try await fixture.settled()
        XCTAssertEqual(repository.writes.count, 1)
    }

    @MainActor
    func testNoPreviousDeletedAndArchivedTasksOpenMenuWithoutWrites() async throws {
        for remembered in [nil, "deleted-task", archivedTask.id] {
            let repository = MemoryLastTrackedTasks()
            if let remembered { repository.save(taskID: remembered, for: .local) }
            let fixture = Fixture(lastTrackedTasks: repository)
            defer { fixture.cleanup() }
            try await fixture.start(TaskListResources(tasks: [firstTask, archivedTask], active: nil))
            let count = fixture.client.operations.count
            XCTAssertEqual(fixture.features.menuBar.performMenuPrimaryAction(), .openMenu)
            XCTAssertEqual(fixture.client.operations.count, count)
            let label = TrackerMenuLabelContent(fixture.features.menuSources.read(), showDailyTotal: false)
            XCTAssertEqual(label.indicator.taskID, remembered)
            XCTAssertFalse(label.indicator.isRunning)
            if remembered == nil { XCTAssertEqual(label.help, "No task tracked yet") }
            if remembered == "deleted-task" {
                XCTAssertEqual(label.help, "Stopped. Last tracked task is no longer available")
            }
            if remembered == archivedTask.id { XCTAssertEqual(label.help, "Stopped. Last tracked: Archived task") }
        }
    }

    @MainActor
    func testRestartLoadsLastIdentityAndResolvesRenamedTaskFromConfirmedResources() async throws {
        let repository = MemoryLastTrackedTasks()
        repository.save(taskID: firstTask.id, for: .local)
        let fixture = Fixture(lastTrackedTasks: repository)
        defer { fixture.cleanup() }
        XCTAssertEqual(fixture.features.menuBar.lastTrackedTaskID, firstTask.id)
        XCTAssertEqual(fixture.features.menuBar.performMenuPrimaryAction(), .disabled)
        let renamed = TaskItem(id: firstTask.id, name: "Renamed task", archived: false, latestStart: nil)
        try await fixture.start(TaskListResources(tasks: [renamed], active: nil))
        let label = TrackerMenuLabelContent(fixture.features.menuSources.read(), showDailyTotal: false)
        XCTAssertEqual(label.help, "Stopped. Last tracked: Renamed task")
        XCTAssertEqual(label.indicator.color, TaskColor.forTaskID(firstTask.id))
        XCTAssertEqual(fixture.features.menuBar.menuPrimaryAction, .start(taskID: firstTask.id))
    }

    @MainActor
    func testOfflineStateDisablesStatusItemWritesAndRetainsTheLastTask() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        try await fixture.start(TaskListResources(tasks: [firstTask], active: activeWorklog))
        fixture.sync.refresh()
        let refresh = try await fixture.client.next()
        refresh.fail(BridgeFailure(message: "Offline"))
        try await fixture.settled()
        XCTAssertEqual(fixture.features.menuBar.performMenuPrimaryAction(), .disabled)
        let label = TrackerMenuLabelContent(fixture.features.menuSources.read(), showDailyTotal: false)
        XCTAssertFalse(label.indicator.isRunning)
        XCTAssertEqual(label.help, "Tracking status unavailable. Last confirmed task: First task")
        XCTAssertEqual(fixture.features.menuBar.lastTrackedTaskID, firstTask.id)
        let count = fixture.client.operations.count
        XCTAssertEqual(fixture.features.menuBar.performMenuPrimaryAction(), .disabled)
        XCTAssertEqual(fixture.client.operations.count, count)
    }

    @MainActor
    func testConnectionInFlightLeavesStatusItemTrackingUsable() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        try await fixture.start(TaskListResources(tasks: [firstTask], active: activeWorklog))
        let connecting = Task { await fixture.features.connection.connect(serverSettings) }
        let connection = try await fixture.client.next()
        XCTAssertTrue(fixture.features.connection.changing)
        XCTAssertEqual(fixture.features.menuBar.performMenuPrimaryAction(), .stop(worklogID: activeWorklog.id))
        let stop = try await fixture.client.next()
        XCTAssertEqual(stop.operation, .stop(worklog: activeWorklog.id, at: "2025-01-01T00:00:00.000Z"))
        XCTAssertEqual(fixture.features.menuBar.menuPrimaryAction, .disabled)
        connection.fail(BridgeFailure(message: "Connection rejected"))
        let connected = try await fixture.taskValue(connecting)
        XCTAssertFalse(connected)
        stop.succeed(TaskListResources(tasks: [firstTask], active: nil))
        let history = try await fixture.client.next()
        XCTAssertEqual(history.operation, .history(task: firstTask.id, cursor: nil))
        history.succeed(emptyPage)
        try await fixture.settled()
        XCTAssertNil(fixture.features.tracking.active)
        XCTAssertNil(fixture.features.tracking.recordedError)
    }

    @MainActor
    func testFailedConnectionKeepsIdentityAndSuccessfulSwitchLoadsOnlyItsTask() async throws {
        let repository = MemoryLastTrackedTasks()
        repository.save(taskID: secondTask.id, for: serverSettings)
        let fixture = Fixture(lastTrackedTasks: repository)
        defer { fixture.cleanup() }
        try await fixture.start(TaskListResources(tasks: [firstTask], active: activeWorklog))
        let failedSwitch = Task { await fixture.features.connection.connect(serverSettings) }
        let failedRequest = try await fixture.client.next()
        failedRequest.fail(BridgeFailure(message: "Unavailable server"))
        let failed = try await fixture.taskValue(failedSwitch)
        XCTAssertFalse(failed)
        XCTAssertEqual(fixture.features.menuBar.lastTrackedTaskID, firstTask.id)
        XCTAssertEqual(fixture.features.connection.settings, .local)
        let switchServer = Task { await fixture.features.connection.connect(serverSettings) }
        let connect = try await fixture.client.next()
        connect.succeed(TaskListResources(tasks: [secondTask], active: nil))
        let remoteHistory = try await fixture.client.next()
        remoteHistory.succeed(emptyPage)
        let connected = try await fixture.taskValue(switchServer)
        XCTAssertTrue(connected)
        try await fixture.settled()
        XCTAssertEqual(fixture.features.menuBar.lastTrackedTaskID, secondTask.id)
        XCTAssertEqual(fixture.features.menuBar.menuPrimaryAction, .start(taskID: secondTask.id))
        XCTAssertEqual(repository.load(for: .local)?.taskID, firstTask.id)
        XCTAssertEqual(repository.load(for: serverSettings)?.taskID, secondTask.id)
    }

    @MainActor
    func testFailedStartDoesNotRememberAttemptedTaskAndReconcilesBeforeClicks() async throws {
        let repository = MemoryLastTrackedTasks()
        repository.save(taskID: firstTask.id, for: .local)
        let fixture = Fixture(lastTrackedTasks: repository)
        defer { fixture.cleanup() }
        try await fixture.start(TaskListResources(tasks: [firstTask, secondTask], active: nil))
        fixture.features.tracking.startTracking(taskID: secondTask.id)
        let start = try await fixture.client.next()
        start.fail(BridgeFailure(message: "Rejected start"))
        let reconciliation = try await fixture.client.next()
        XCTAssertEqual(reconciliation.operation, .refresh(fixture.features.connection.settings))
        XCTAssertEqual(fixture.features.menuBar.performMenuPrimaryAction(), .disabled)
        XCTAssertEqual(fixture.features.menuBar.lastTrackedTaskID, firstTask.id)
        reconciliation.succeed(TaskListResources(tasks: [firstTask, secondTask], active: nil))
        try await fixture.settled()
        XCTAssertEqual(fixture.features.menuBar.lastTrackedTaskID, firstTask.id)
        XCTAssertEqual(fixture.features.menuBar.menuPrimaryAction, .start(taskID: firstTask.id))
        XCTAssertEqual(repository.writes.count, 1)
    }

    @MainActor
    func testOpenMenuFreezesDotButLiveClickUsesLatestConfirmedWorklog() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        try await fixture.start(TaskListResources(tasks: [firstTask, secondTask], active: activeWorklog))
        let menu = MenuHarness(fixture, showDailyTotal: false)
        let observer = menu.observer
        observer.menuOpened()
        fixture.scheduler.poll?.fire()
        let refresh = try await fixture.client.next()
        let replacement = WorklogItem(id: "replacement", taskId: secondTask.id, start: activeWorklog.start, end: nil)
        refresh.succeed(TaskListResources(tasks: [firstTask, secondTask], active: replacement))
        let history = try await fixture.client.next()
        history.succeed(emptyPage)
        try await fixture.settled()
        try await menu.settled()
        XCTAssertEqual(observer.label.indicator.taskID, firstTask.id)
        XCTAssertEqual(fixture.features.menuBar.menuPrimaryAction, .stop(worklogID: replacement.id))
        observer.menuClosed()
        XCTAssertEqual(observer.label.indicator.taskID, secondTask.id)
        XCTAssertEqual(observer.label.status, "Tracking: Second task")
    }

    @MainActor
    func testScreenLockBlocksStatusClickWithoutOverridingAutomation() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        try await fixture.start(TaskListResources(tasks: [firstTask], active: activeWorklog))
        fixture.trackingAutomation.setScreenLocked(true, at: fixture.clock.now)
        let count = fixture.client.operations.count
        XCTAssertEqual(fixture.features.menuBar.performMenuPrimaryAction(), .disabled)
        XCTAssertEqual(fixture.client.operations.count, count)
        fixture.trackingAutomation.setScreenLocked(false, at: fixture.clock.now)
        XCTAssertEqual(fixture.features.menuBar.menuPrimaryAction, .stop(worklogID: activeWorklog.id))
    }
}

@MainActor
private extension MenuBarStore {
    /// Builds the store for tests of the remembered task, which read no other store.
    convenience init(repository: (any LastTrackedTaskRepository)?, settings: ConnectionSettings) {
        let automation = TrackingAutomationStore(
            repository: MemoryTrackingPreferences(), client: FakeClient(), clock: FakeClock(),
            tracking: TrackingStore())
        let scheduler = FakeScheduler()
        let displayClock = DisplayClock(scheduler: scheduler)
        let catalog = TaskCatalogStore()
        let tracking = TrackingStore()
        self.init(
            repository: repository, connection: ConnectionStore(settings: settings), catalog: catalog,
            tracking: tracking,
            taskCopying: TaskCopying(
                catalog: catalog,
                dailyTotals: DailyTotalsStore(
                    rules: FakeWorklogRules(), connection: ConnectionStore(settings: settings),
                    catalog: catalog,
                    tracking: tracking, clock: FakeClock(), scheduler: scheduler, displayClock: displayClock,
                    calendar: .autoupdatingCurrent),
                tracking: tracking),
            automation: automation, displayClock: displayClock)
    }
}
