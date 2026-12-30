import Foundation
import Observation

/// What the tracking pill shows for one task: the running worklog, or the selected task it would start.
public struct TrackingPillState: Equatable, Sendable {
    public enum Mode: Equatable, Sendable {
        case running(worklogID: String, elapsedSeconds: Int?)
        case idle
    }

    public let mode: Mode
    public let taskID: String
    public let name: String
    /// The task's project, or `nil` without one.
    public let projectName: String?

    public var isRunning: Bool { mode != .idle }

    /// The elapsed time of the running worklog, or `nil` while idle or before the tracker state is confirmed.
    public var elapsed: DurationText? {
        guard case .running(_, let seconds?) = mode else { return nil }
        return DurationText(seconds: seconds)
    }

    /// The button's accessibility label. The native E2E tests look the button up by it.
    public var actionLabel: String { isRunning ? "Stop tracking" : "Start tracking" }

    /// The tooltip, which names the action, the task and its project.
    public func help(stale: Bool) -> String {
        let action = "\(actionLabel) \([name, projectName].compactMap(\.self).joined(separator: ", "))"
        return stale ? "\(action). The connection is stale." : action
    }

    /// The task name, its project, the spoken duration while running, and the stale note.
    public func accessibilityValue(stale: Bool) -> String {
        var parts = [name, projectName].compactMap(\.self)
        if case .running(_, let seconds?) = mode { parts.append(spokenDuration(seconds)) }
        if stale { parts.append("connection stale") }
        return parts.joined(separator: ", ")
    }
}

/// The toolbar's one start and stop control. It shows the running task, or the selected task while nothing runs, and
/// one click stops or starts it.
///
/// While its own request is in flight the pill keeps showing the state from the moment of the click, so the reload
/// doesn't flicker through intermediate states. After a stop from the pill succeeds, it announces the stop.
@Observable
public final class TrackingPill {
    /// The state from the moment of the click, shown while the request it sent is in flight. `TrackingStore` calls back
    /// right after it ends the request, so this is set exactly while the pill's own request runs.
    private var frozen: TrackingPillState?
    /// Posts a VoiceOver announcement. The app sets it; tests record the calls.
    @ObservationIgnored public var announce: @MainActor (String) -> Void = { _ in }
    private let tracking: TrackingStore
    private let catalog: TaskCatalogStore
    private let projects: ProjectStore
    private let navigation: NavigationStore
    private let connection: ConnectionStore
    private let availability: TrackingAvailability

    init(
        tracking: TrackingStore, catalog: TaskCatalogStore, projects: ProjectStore, navigation: NavigationStore,
        connection: ConnectionStore, availability: TrackingAvailability
    ) {
        self.tracking = tracking
        self.catalog = catalog
        self.projects = projects
        self.navigation = navigation
        self.connection = connection
        self.availability = availability
    }

    /// The state to show, or `nil` when the pill shows `emptyText`: no known task runs and no active task is selected.
    public var shown: TrackingPillState? {
        if let frozen { return frozen }
        return current
    }

    /// What the pill reads while it has no state to show. Before the first confirmed task list the app doesn't know
    /// whether a task runs, so the pill reads the connection status, such as "Unavailable".
    public var emptyText: String { connection.confirmed ? "Nothing running" : connection.statusText }

    /// `emptyText` for VoiceOver, with the stale note once the shown state is only the last confirmed one.
    public var emptyAccessibilityLabel: String {
        connection.confirmed && connection.stale ? "\(emptyText), connection stale" : emptyText
    }

    /// Whether the tracker can't be reached, so the pill shows the outage glyph.
    public var isUnavailable: Bool { connection.isUnavailable }

    /// The task of the shown state. Unlike `shown`, it doesn't change with the elapsed time, so a sidebar row can read
    /// it without redrawing every second.
    public var taskID: String? {
        if let frozen { return frozen.taskID }
        return tracking.active?.taskId ?? idleTask?.id
    }

    /// Whether a click can send a request now. A stale connection or a request in flight disables the pill.
    public var isEnabled: Bool {
        guard let shown else { return false }
        return shown.isRunning ? availability.canStop : availability.canStart(taskID: shown.taskID)
    }

    /// Whether the pill's own request is in flight. The view keeps the clicked look while it waits; a request sent
    /// from elsewhere dims the pill like any disabled state.
    public var isInFlight: Bool { frozen != nil }

    public var isStale: Bool { connection.stale }

    /// Stops the running task, or starts the selected one while nothing runs.
    public func click() {
        // `isEnabled` makes the same checks as the store, so the store sends the request and calls back.
        guard isEnabled, let pill = current else { return }
        frozen = pill
        switch pill.mode {
        case .running(let worklogID, _):
            tracking.stopTracking(worklogID: worklogID) { [weak self] in self?.finishStop(of: pill.name) }
        case .idle:
            tracking.startTracking(taskID: pill.taskID) { [weak self] in self?.frozen = nil }
        }
    }

    /// Shows the pill's task and changes to its tab.
    public func showTask() {
        guard let shown else { return }
        navigation.showTask(id: shown.taskID)
    }

    private var current: TrackingPillState? {
        if let active = tracking.active {
            let task = catalog.tasks.first { $0.id == active.taskId }
            return TrackingPillState(
                mode: .running(worklogID: active.id, elapsedSeconds: tracking.elapsedSeconds), taskID: active.taskId,
                name: task?.name ?? "Unknown task", projectName: projects.name(projectID: task?.projectId))
        }
        guard let task = idleTask else { return nil }
        return TrackingPillState(
            mode: .idle, taskID: task.id, name: task.name, projectName: projects.name(projectID: task.projectId))
    }

    /// The shown task while it's active, which the pill offers while nothing runs. The day overview shows none.
    private var idleTask: TaskItem? {
        guard let task = navigation.shownTask, !task.archived else { return nil }
        return task
    }

    private func finishStop(of name: String) {
        frozen = nil
        if tracking.active == nil, tracking.error == nil {
            announce("Stopped \(name).")
        }
    }
}
