import Foundation

/// Decides whether a loaded task list reloads the worklogs that the window shows.
///
/// The worklog history and the day overview share it (ADR 0071). A task list says when the running worklog or a task's
/// latest start changed, but not when another client corrected, split, moved or deleted an older worklog. The age limit
/// covers those changes, so the window never shows them much later than a minute.
enum ReloadRule {
    static let maximumAge: TimeInterval = 60

    /// Whether to reload: the task list shows a change, it ends a stale connection, or the last load started at least a
    /// minute from `now`. A clock that moved back counts too. `loadedAt` is `nil` before the first load, which the
    /// stores start themselves.
    static func reloads(changed: Bool, connectionWasStale: Bool, loadedAt: Date?, now: Date) -> Bool {
        changed || connectionWasStale || loadedAt.map { abs(now.timeIntervalSince($0)) >= maximumAge } ?? false
    }
}
