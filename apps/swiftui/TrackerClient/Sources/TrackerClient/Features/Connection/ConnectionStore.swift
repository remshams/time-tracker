import Foundation
import Observation

/// Holds the connection settings and status for the whole app.
///
/// Views read the public properties, connect to other settings and retry a failed connection; `TrackerSync` writes the
/// properties too. The stores that read in the background, such as the history and the day overview, record their
/// read failures here (ADR 0053). Each property is assigned only when its value changes, so an unchanged poll redraws
/// no connection reader.
@Observable
public final class ConnectionStore: ChangeGuardedStore {
    public private(set) var settings: ConnectionSettings
    public private(set) var statusText = "Connecting"
    public private(set) var message: String?
    public private(set) var changing = false
    public private(set) var stale = true
    public private(set) var confirmed = false
    /// Why the tracker can't be reached: the last failed task list, or the last read that failed because the tracker is
    /// unavailable or speaks another protocol. Panels such as the history and the day overview show it when they have no
    /// error of their own. The next task list clears it. Unlike `message`, a rejected connection change doesn't replace
    /// it.
    public private(set) var failure: String?
    /// Whether the tracker can't be reached, unlike `stale`, which also holds while the first task list loads.
    public var isUnavailable: Bool { failure != nil }
    // Only polling and refresh read these.
    @ObservationIgnored private(set) var failures = 0
    @ObservationIgnored private(set) var protocolBlocked = false
    /// Opens the given settings, saves them and resets and reloads the stores, so that `TrackerSync` can switch the
    /// connection. Throws when the tracker rejects the settings. `TrackerFeatures` sets it once, after it creates
    /// `TrackerSync`, which needs this store.
    // owned-state-exception: a command that `TrackerFeatures` points at `TrackerSync` once, which needs this store.
    @ObservationIgnored var switchConnection: @MainActor (ConnectionSettings) async throws -> Void = { _ in }
    /// Reloads the task list now. `TrackerFeatures` sets it to `TrackerSync`'s refresh.
    // owned-state-exception: a command that `TrackerFeatures` points at `TrackerSync` once, which needs this store.
    @ObservationIgnored var refreshTaskList: @MainActor () -> Void = {}
    /// Reports a recorded failure once it counts, because the backoff of the next poll depends on the count.
    /// `TrackerFeatures` sets it to `TrackerSync.connectionFailed()`.
    // owned-state-exception: a command that `TrackerFeatures` points at `TrackerSync` once, which needs this store.
    @ObservationIgnored var connectionFailed: @MainActor () -> Void = {}

    init(settings: ConnectionSettings) { self.settings = settings }

    /// Switches to `settings`, saves them and loads their task list and today's totals. Returns false when
    /// another change is running or the tracker rejects the settings; the current connection then stays.
    public func connect(_ settings: ConnectionSettings) async -> Bool {
        guard !changing else { return false }
        beginChange()
        defer { endChange() }
        do {
            try await switchConnection(try settings.normalized())
        } catch {
            rejectChange(error)
            return false
        }
        return true
    }

    /// Reloads the task list now, for example after a failed connection. Does nothing before the first load starts,
    /// while the Mac sleeps or while a refresh runs.
    public func refresh() { refreshTaskList() }

    func beginChange() { set(\.changing, true) }

    func endChange() { set(\.changing, false) }

    func rejectChange(_ failure: Error) {
        set(\.message, "Connection unchanged. \(failure.localizedDescription)")
    }

    /// Takes in the settings of a new connection.
    func acceptConnection(_ settings: ConnectionSettings) { set(\.settings, settings) }

    /// Marks the connection as confirmed and current after the tracker sent a task list: resets the failure count,
    /// lifts an incompatible-server block, shows the connected status and clears the message.
    func acceptTaskList() {
        set(\.confirmed, true)
        set(\.stale, false)
        failures = 0
        protocolBlocked = false
        set(\.statusText, settings.mode == .local ? "Local database" : "Connected")
        set(\.message, nil)
        set(\.failure, nil)
    }

    /// Marks the connection as failed, counts the failure and then calls `connectionFailed`.
    func recordFailure(_ failure: Error) {
        set(\.stale, true)
        failures += 1
        protocolBlocked = (failure as? BridgeFailure)?.kind == "protocol"
        set(\.statusText, protocolBlocked ? "Incompatible server" : "Unavailable")
        set(\.message, failure.localizedDescription)
        set(\.failure, failure.localizedDescription)
        connectionFailed()
    }

    /// Records a failed read, such as a history page or today's report, when the tracker is unavailable or speaks
    /// another protocol. An unavailable tracker gets the poll that recovers the connection; a protocol mismatch
    /// blocks polling. Other failures leave the connection alone. The bridge never marks a read failure as uncertain.
    func recordReadFailure(_ failure: Error) {
        guard let bridgeFailure = failure as? BridgeFailure,
            bridgeFailure.kind == "unavailable" || bridgeFailure.kind == "protocol"
        else { return }
        recordFailure(failure)
    }
}

public enum TrackerPollingPolicy {
    public static func interval(visible: Bool, failures: Int) -> TimeInterval {
        let base: TimeInterval = visible ? 5 : 60
        let backoff = 5 * pow(2, Double(min(max(failures - 1, 0), 4)))
        return max(base, min(60, backoff))
    }
}
