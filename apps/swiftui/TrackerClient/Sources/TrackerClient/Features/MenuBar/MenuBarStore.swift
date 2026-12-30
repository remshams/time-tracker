import Foundation
import Observation

public enum MenuPrimaryAction: Equatable, Sendable {
    case stop(worklogID: String)
    case start(taskID: String)
    case openMenu
    case disabled
}

public extension ConnectionSettings {
    var trackingIdentityKey: String {
        mode == .local ? "local" : "server:\(serverURL.trimmingCharacters(in: .whitespacesAndNewlines))"
    }
}

/// Holds the menu bar's own state for the whole app: the last tracked task of the current connection. It also runs
/// the status item's primary action and turns the menu bar clock on and off.
///
/// The menu reads `lastTrackedTaskID`; `TrackerSync` calls `acceptTaskList` after each task list. The task is
/// remembered per connection and saved to the repository, so switching connections back restores it. The menu's
/// copy actions read the task and its time today through `TaskCopying`.
@Observable
public final class MenuBarStore: ChangeGuardedStore {
    public private(set) var lastTrackedTaskID: String?
    private let repository: (any LastTrackedTaskRepository)?
    @ObservationIgnored private var remembered: [String: LastTrackedTask] = [:]
    private let connection: ConnectionStore
    private let catalog: TaskCatalogStore
    private let tracking: TrackingStore
    private let taskCopying: TaskCopying
    private let automation: TrackingAutomationStore
    private let displayClock: DisplayClock
    private var availability: TrackingAvailability {
        TrackingAvailability(connection: connection, catalog: catalog, tracking: tracking)
    }

    init(
        repository: (any LastTrackedTaskRepository)?, connection: ConnectionStore, catalog: TaskCatalogStore,
        tracking: TrackingStore, taskCopying: TaskCopying, automation: TrackingAutomationStore,
        displayClock: DisplayClock
    ) {
        self.repository = repository
        self.connection = connection
        self.catalog = catalog
        self.tracking = tracking
        self.taskCopying = taskCopying
        self.automation = automation
        self.displayClock = displayClock
        let settings = connection.settings
        let saved = repository?.load(for: settings)
        lastTrackedTaskID = saved?.taskID
        remembered[settings.trackingIdentityKey] = saved
    }

    /// What a click on the status item does now: stop the running worklog, start the last tracked task, or open the
    /// menu. Disabled while the screen is locked or no tracking request can be sent.
    var menuPrimaryAction: MenuPrimaryAction {
        guard !automation.locked, availability.canSend else { return .disabled }
        if let active = tracking.active { return .stop(worklogID: active.id) }
        let lastTrackedTask = lastTrackedTaskID.flatMap { id in catalog.tasks.first { $0.id == id } }
        guard let task = lastTrackedTask, !task.archived else { return .openMenu }
        return .start(taskID: task.id)
    }

    /// Runs `menuPrimaryAction` and returns it, so the caller can open the menu for `.openMenu`.
    @discardableResult
    public func performMenuPrimaryAction() -> MenuPrimaryAction {
        let action = menuPrimaryAction
        switch action {
        case .stop(let worklogID): tracking.stopTracking(worklogID: worklogID)
        case .start(let taskID): tracking.startTracking(taskID: taskID)
        case .openMenu, .disabled: break
        }
        return action
    }

    /// The text a copy action copies for `taskID`, or `nil` when there is nothing to copy. A dropdown opened on one
    /// data source must not copy from another, so `connection` must still be the current one.
    public func menuCopyValue(
        _ action: TaskCopyAction, taskID: String, connection: ConnectionSettings
    ) -> String? {
        guard self.connection.settings == connection else { return nil }
        return taskCopying.value(action, taskID: taskID)
    }

    /// Refreshes the clock values once a minute while a timer runs, so the menu bar's daily total keeps counting
    /// while no window or menu is open. The app turns this on while the menu bar shows the daily total.
    public func setClockEnabled(_ enabled: Bool) { displayClock.setMenuBarTotalShown(enabled) }

    /// Takes in a loaded task list: records the running task, or else the last tracked one, and saves it for the tracker
    /// that `settings` point to.
    func acceptTaskList(_ resources: TaskListResources, settings: ConnectionSettings) {
        let key = settings.trackingIdentityKey
        let stored = remembered[key] ?? repository?.load(for: settings)
        let taskID = resources.active?.taskId ?? Self.idleTaskID(in: resources.tasks, stored: stored)
        set(\.lastTrackedTaskID, taskID)
        guard let taskID else { return }
        let starts = resources.tasks.compactMap { task in task.latestStart.map { (task.id, $0) } }
        let recorded = LastTrackedTask(
            taskID: taskID, latestStarts: Dictionary(starts, uniquingKeysWith: { first, _ in first }))
        if stored != recorded { repository?.save(recorded, for: settings) }
        remembered[key] = recorded
    }

    /// The last tracked task while nothing runs. The stored one stays, unless another task got a later start than in the
    /// list before, for example because another client tracked it, and that start is also later than the stored task's.
    /// A later start than the stored task's alone proves nothing, because the start of a worklog can be moved back.
    private static func idleTaskID(in tasks: [TaskItem], stored: LastTrackedTask?) -> String? {
        let previous = tasks.first { $0.id == stored?.taskID }
        if let stored, previous == nil { return stored.taskID }
        let tracked = tasks.filter {
            isLater($0.latestStart, than: stored?.latestStarts[$0.id])
                && isLater($0.latestStart, than: previous?.latestStart)
        }
        return tracked.max(by: isLessRecent)?.id ?? stored?.taskID
    }

    private static func isLessRecent(_ left: TaskItem, _ right: TaskItem) -> Bool {
        if left.latestStart == right.latestStart { return left.id > right.id }
        return isLater(right.latestStart, than: left.latestStart)
    }

    /// Whether `start` is a time after `other`, or a time at all when `other` is none.
    private static func isLater(_ start: String?, than other: String?) -> Bool {
        guard let start = parseTimestamp(start) else { return false }
        return parseTimestamp(other).map { start > $0 } ?? true
    }
}
