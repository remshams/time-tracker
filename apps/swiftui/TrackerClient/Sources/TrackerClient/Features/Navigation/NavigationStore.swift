import Foundation
import Observation

/// Owns what the main window's detail pane shows for the whole app: the day overview or the task that the catalog
/// selects in the current tab. It also hands the keyboard to the overview after ⌘0.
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
    /// Whether the user asked for the overview with the keyboard and it hasn't taken the focus yet. The request waits
    /// while the window opens or the empty state covers the overview, and ends when a task shows.
    public private(set) var dayOverviewAwaitsFocus = false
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

    var shownTask: TaskItem? { showsDayOverview ? nil : catalog.selectedTask }

    /// What the detail pane, the window title and the tracking pill follow.
    public var destination: DetailDestination {
        if catalog.isConfirmedEmpty { return .noTasks }
        if showsDayOverview { return .dayOverview }
        if let task = shownTask { return .task(task) }
        return .nothingSelected
    }

    /// Shows the day overview. The tab keeps its selected task, which shows again when the user picks it. With
    /// `focused`, the overview also takes the keyboard from the sidebar, even when it already shows.
    public func showDayOverview(focused: Bool = false) {
        set(\.pane, .dayOverview)
        set(\.dayOverviewAwaitsFocus, focused)
    }

    /// Ends the request that `showDayOverview(focused:)` made. The overview calls it when it takes the focus.
    public func dayOverviewTookFocus() {
        set(\.dayOverviewAwaitsFocus, false)
    }

    /// Changes to the task's tab, expands its project in the sidebar and shows it, as when the user picks it in the
    /// sidebar, the summary bar or the tracking pill. Does nothing for a task the catalog doesn't hold.
    public func showTask(id taskID: String) {
        guard let task = catalog.tasks.first(where: { $0.id == taskID }) else { return }
        show(task)
    }

    /// Changes to the tab of a task the tracker just created, expands its project and shows it. The reload before this
    /// call may have failed; the catalog then doesn't hold the task, so the tab of `created` selects a task as in
    /// `TaskCatalogStore.changeTab(_:)`, and an overview stays shown.
    func show(_ created: TaskItem) {
        catalog.selectTask(created)
        groups.expand(projectID: created.projectId)
        if catalog.selectedTaskID == created.id {
            set(\.pane, .task)
            set(\.dayOverviewAwaitsFocus, false)
        }
    }
}
