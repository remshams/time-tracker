import Foundation
import Observation

/// Holds the running worklog, the tracking error, the in-flight flag and the elapsed time for the whole app, and starts
/// and stops tracking from the window, the menu bar and Quick Track.
///
/// Views read the public properties, start and stop tracking and dismiss the error; `TrackerSync` hands in each loaded
/// task list. `TrackingAvailability` decides which requests are possible right now. Each observed property is assigned
/// only when its value changes, so a `DisplayClock` tick redraws the elapsed time only when the shown second changes.
@Observable
public final class TrackingStore: ChangeGuardedStore {
    public private(set) var active: WorklogItem?
    /// The failure of the last tracking request. The menu and Quick Track show it as text.
    public private(set) var error: String? {
        didSet { showAlertIfPossible() }
    }
    /// Whether the tracker window shows `error` as an alert. Only an open window does, because presenting an alert
    /// opens a closed one, and not for an error that Quick Track shows.
    public private(set) var showsAlert = false {
        didSet { gate.update(self, kind: .alert, isShown: showsAlert) }
    }
    public private(set) var isSubmitting = false
    /// The worklog that this app stopped last, with its end. The task list only says that it no longer runs.
    private(set) var lastStopped: WorklogItem?
    /// The whole seconds of the running worklog, or `nil` while nothing runs or before the tracker state is confirmed.
    private(set) var elapsedSeconds: Int?

    /// Where the running worklog has reached: its start plus the elapsed seconds, or `nil` while nothing runs or the
    /// elapsed time is unknown. A view that reads it redraws every second while a worklog runs.
    public var runningEnd: Date? {
        active.flatMap { active in
            parseTimestamp(active.start).flatMap { start in
                elapsedSeconds.map { start.addingTimeInterval(Double($0)) }
            }
        }
    }
    // A failed tracking request, auto-pause or auto-resume records its error here. The flow that sent the request
    // shows it once its reload returns, so the alert appears over the reloaded state.
    @ObservationIgnored private(set) var recordedError: String?
    @ObservationIgnored private var trackerWindowOpen = false
    @ObservationIgnored private var quickTrackOpen = false
    // The elapsed time is measured from these with the monotonic uptime, so views don't observe them.
    @ObservationIgnored private var timerBase: TimeInterval = 0
    @ObservationIgnored private var timerAnchor: TimeInterval = 0
    /// Cancels a pending auto-resume before a tracking request. `TrackerFeatures` sets it to
    /// `TrackingAutomationStore`'s cancel.
    // owned-state-exception: `TrackerFeatures` points this command at the auto-pause store once, which needs this store.
    @ObservationIgnored var cancelAutoResume: @MainActor () -> Void = {}
    /// Reloads the task list after a tracking request. `TrackerFeatures` sets it to `TrackerSync`'s reload.
    // owned-state-exception: a command that `TrackerFeatures` points at `TrackerSync` once, which needs this store.
    @ObservationIgnored var reloadTaskList: @MainActor () async -> Void = {}
    private let client: any TrackerClient
    private let clock: any TrackerClock
    private let connection: ConnectionStore
    private let catalog: TaskCatalogStore
    private let groups: TaskGroupStore
    private let gate: PresentationGate
    private let displayClock: DisplayClock

    init(
        client: any TrackerClient, clock: any TrackerClock, connection: ConnectionStore, catalog: TaskCatalogStore,
        groups: TaskGroupStore, gate: PresentationGate, displayClock: DisplayClock
    ) {
        self.client = client
        self.clock = clock
        self.connection = connection
        self.catalog = catalog
        self.groups = groups
        self.gate = gate
        self.displayClock = displayClock
        displayClock.onTick { [weak self] in self?.refreshElapsedSeconds() }
    }

    private var availability: TrackingAvailability {
        TrackingAvailability(connection: connection, catalog: catalog, tracking: self)
    }

    /// Starts tracking `taskID`, which stops the running worklog first, and calls `finished` once the request and
    /// its reload end. `accepted` runs before the reload, and only when the tracker accepted the request. It then also
    /// turns off a project filter that hides the task in the sidebar. `at` backdates the start, and the stop of the
    /// running worklog, to an earlier time; the core rejects a time that isn't after the running worklog's start. Does
    /// nothing when `TrackingAvailability.canStart(taskID:)` is false.
    public func startTracking(
        taskID: String, at time: Date? = nil, then finished: @escaping @MainActor () -> Void = {},
        accepted: @escaping @MainActor () -> Void = {}
    ) {
        guard availability.canStart(taskID: taskID) else { return }
        let expectedActiveID = active?.id
        let occurredAt = formatTimestamp(time ?? clock.now)
        let projectID = catalog.tasks.first { $0.id == taskID }?.projectId
        sendTracking(then: finished, accepted: accepted) { [groups] client in
            let result = try await client.startTracking(
                taskID: taskID, expectedActiveID: expectedActiveID, occurredAt: occurredAt)
            groups.clearFilter(hiding: projectID)
            return result
        }
    }

    /// Stops the running worklog `worklogID` and calls `finished` once the request and its reload end. `accepted` runs
    /// before the reload, and only when the tracker accepted the request. Does nothing when another worklog runs or
    /// `TrackingAvailability.canStop` is false.
    public func stopTracking(
        worklogID: String, then finished: @escaping @MainActor () -> Void = {},
        accepted: @escaping @MainActor () -> Void = {}
    ) {
        guard availability.canStop, active?.id == worklogID else { return }
        let occurredAt = formatTimestamp(clock.now)
        sendTracking(then: finished, accepted: accepted) { client in
            try await client.stopTracking(worklogID: worklogID, occurredAt: occurredAt)
        }
    }

    /// Hides the tracking error.
    public func dismissError() { clearError() }

    /// Reports whether the tracker window is open. An error that appeared while it was closed shows once it opens.
    public func setTrackerWindowOpen(_ open: Bool) {
        trackerWindowOpen = open
        showAlertIfPossible()
    }

    /// `TrackerSync` reports whether the Quick Track dialog shows. Closing it drops the error it showed, because the
    /// user saw it there. A failure that still waits for its reload stays recorded.
    func setQuickTrackOpen(_ open: Bool) {
        quickTrackOpen = open
        if !open && !showsAlert && error != nil { clearError() }
    }

    private func showAlertIfPossible() {
        set(\.showsAlert, error != nil && (showsAlert || trackerWindowOpen && !quickTrackOpen))
    }

    private func sendTracking(
        then finished: @escaping @MainActor () -> Void, accepted: @escaping @MainActor () -> Void,
        _ request: @escaping @MainActor (any TrackerClient) async throws -> TrackingCommandResult
    ) {
        cancelAutoResume()
        clearError()
        beginSubmitting()
        Task { [weak self] in
            guard let self else { return }
            do {
                recordStopped(try await request(client).stopped)
                accepted()
            } catch {
                recordFailure(error)
            }
            await reloadTaskList()
            showRecordedError()
            endSubmitting()
            finished()
        }
    }

    /// Takes in the running worklog of a loaded task list, restarts the timer when another worklog runs or
    /// its start changed, and shows the elapsed time. The connection is confirmed by now, so `TrackerSync` calls this
    /// after `ConnectionStore.acceptTaskList()`.
    func acceptTaskList(active worklog: WorklogItem?) {
        let previous = active
        set(\.active, worklog)
        if previous?.id != active?.id || previous?.start != active?.start {
            resetElapsedAnchor()
        }
        displayClock.setWorklogRunning(active != nil)
        refreshElapsedSeconds()
    }

    /// Measures the running worklog from the current time and shows the elapsed time. `TrackerSync` calls this on wake.
    func resetElapsedAnchor() {
        let now = clock.now
        timerBase = max(0, now.timeIntervalSince(parseTimestamp(active?.start) ?? now))
        timerAnchor = clock.uptime
        refreshElapsedSeconds()
    }

    func elapsed() -> TimeInterval? {
        guard active != nil else { return nil }
        return timerBase + max(0, clock.uptime - timerAnchor)
    }

    private func refreshElapsedSeconds() {
        set(\.elapsedSeconds, connection.confirmed ? elapsed().map { Int($0) } : nil)
    }

    /// Records the worklog that an accepted request stopped, if it stopped one.
    func recordStopped(_ worklog: WorklogItem?) {
        if let worklog { set(\.lastStopped, worklog) }
    }

    func beginSubmitting() { set(\.isSubmitting, true) }

    func endSubmitting() { set(\.isSubmitting, false) }

    /// Records the failure of a tracking request. `showRecordedError()` shows it.
    func recordFailure(_ error: Error) { recordedError = writeFailure(error).localizedDescription }

    /// Shows the recorded failure, or hides the error when none was recorded. The flow that sent a tracking request
    /// calls this after its reload.
    func showRecordedError() { set(\.error, recordedError) }

    /// Drops the recorded failure and hides the error.
    func clearError() {
        recordedError = nil
        set(\.error, nil)
    }

    /// Drops the previous connection's tracking error.
    func acceptConnection() { clearError() }
}
