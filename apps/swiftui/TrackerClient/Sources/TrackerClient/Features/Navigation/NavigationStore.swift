import Foundation
import Observation

/// Owns what the main window's detail pane shows for the whole app: the day overview or the task that the catalog
/// selects in the current tab.
///
/// Views show the overview or a task through this store, and the task creation dialog shows a created task through it.
/// `TaskCatalogStore` keeps each tab's selected task, and this store hides it while the overview shows. The history
/// and the overview observe `shownTaskID` and `showsDayOverview` and load on their own, so no store tells them
/// about a change. The store lives as long as the app, so a reopened window shows the overview again; nothing saves
/// it across launches.
@Observable
public final class NavigationStore: ChangeGuardedStore {
    /// What the detail pane shows while the tracker has tasks.
    public enum Pane: Equatable, Sendable {
        case dayOverview
        /// The catalog's selected task in the current tab.
        case task
    }

    /// The overview stays shown across tab changes, task list reloads and connection changes, until the user shows a
    /// task.
    public private(set) var pane: Pane = .task
    private let catalog: TaskCatalogStore
    private let groups: TaskGroupStore

    init(catalog: TaskCatalogStore, groups: TaskGroupStore) {
        self.catalog = catalog
        self.groups = groups
    }

    /// Whether the user chose the day overview. The empty state can still cover it; `destination` says what shows.
    public var showsDayOverview: Bool { pane == .dayOverview }

    /// The task the detail pane shows, or `nil` while the overview or nothing is selected.
    public var shownTaskID: String? { showsDayOverview ? nil : catalog.selectedTaskID }

    public var shownTask: TaskItem? { showsDayOverview ? nil : catalog.selectedTask }

    /// What the detail pane, the window title and the tracking pill follow.
    public var destination: DetailDestination {
        if catalog.isConfirmedEmpty { return .noTasks }
        if showsDayOverview { return .dayOverview }
        if let task = shownTask { return .task(task) }
        return .nothingSelected
    }

    /// Shows the day overview. The tab keeps its selected task, which shows again when the user picks it.
    public func showDayOverview() {
        set(\.pane, .dayOverview)
    }

    /// Changes to the task's tab, expands its project in the sidebar and shows it, as when the user picks it in the
    /// sidebar, the summary bar or the tracking pill. Does nothing for a task the catalog doesn't hold.
    public func showTask(id taskID: String) {
        guard let task = catalog.tasks.first(where: { $0.id == taskID }) else { return }
        show(task)
    }

    /// Changes to the tab of a task the tracker just created, expands its project and shows it. The reload before this
    /// call may have failed; the catalog then doesn't hold the task, so the tab of `created` restores its remembered
    /// selection or its first task, and an overview stays shown.
    func show(_ created: TaskItem) {
        catalog.selectTask(created)
        groups.expand(projectID: created.projectId)
        if catalog.selectedTaskID == created.id { set(\.pane, .task) }
    }
}
