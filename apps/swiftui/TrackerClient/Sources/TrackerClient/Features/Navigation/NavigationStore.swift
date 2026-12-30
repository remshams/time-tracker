import Foundation
import Observation

/// Owns what the main window's detail pane shows for the whole app: the day overview, or the task or tasks that the
/// catalog selects in the current tab. It also hands the keyboard to the overview after ⌘0.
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
        /// The catalog's selected task or tasks in the current tab.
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

    /// The task the detail pane shows, or `nil` while the overview, several tasks or nothing is selected.
    public var shownTaskID: String? { showsOneTask ? catalog.selectedTaskID : nil }

    var shownTask: TaskItem? { showsOneTask ? catalog.selectedTask : nil }

    private var showsOneTask: Bool { !showsDayOverview && catalog.jointlySelectedTaskIDs.isEmpty }

    /// The tasks the sidebar marks as selected: the shown task or the ones selected together, or none while the
    /// overview shows.
    public var selectedTaskIDs: Set<String> {
        if let shownTaskID { return [shownTaskID] }
        return showsDayOverview ? [] : catalog.jointlySelectedTaskIDs
    }

    /// The tasks that an action on `task`'s row applies to, as in Finder: the ones selected together when `task` is one
    /// of them, in the sidebar's order, or else only `task`.
    public func tasksForAction(on task: TaskItem) -> [TaskItem] {
        guard case .tasks(let tasks) = destination, tasks.contains(where: { $0.id == task.id }) else { return [task] }
        return tasks
    }

    /// What the detail pane, the window title and the tracking pill follow.
    public var destination: DetailDestination {
        if catalog.isConfirmedEmpty { return .noTasks }
        if showsDayOverview { return .dayOverview }
        if let task = shownTask { return .task(task) }
        let together = catalog.jointlySelectedTaskIDs
        if !together.isEmpty {
            return .tasks(groups.byProject(catalog.tasks.filter { together.contains($0.id) }).flatMap(\.tasks))
        }
        return .nothingSelected
    }

    /// Shows the day overview. The tab keeps its selected task, which shows again when the user picks it. With
    /// `focused`, the overview also takes the keyboard from the sidebar, even when it already shows.
    public func showDayOverview(focused: Bool = false) {
        catalog.selectTogether([])
        set(\.pane, .dayOverview)
        set(\.dayOverviewAwaitsFocus, focused)
    }

    /// Ends the request that `showDayOverview(focused:)` made. The overview calls it when it takes the focus.
    public func dayOverviewTookFocus() {
        set(\.dayOverviewAwaitsFocus, false)
    }

    /// Selects the tasks that the user marked in the sidebar, and shows the one or the summary of several. The list can
    /// still name a task that a collapsed project hides, so such a task counts only on its own. Does nothing for none,
    /// because the tab keeps a selected task.
    public func select(_ taskIDs: Set<String>) {
        if taskIDs.count > 1 {
            let shown = groups.shownTasks.map(\.id).filter(taskIDs.contains)
            guard shown.count < 2 else {
                catalog.selectTogether(Set(shown))
                return showTaskPane()
            }
            if let taskID = shown.first { showTask(id: taskID) }
        } else if let taskID = taskIDs.first {
            showTask(id: taskID)
        }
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
        if catalog.selectedTaskID == created.id { showTaskPane() }
    }

    private func showTaskPane() {
        set(\.pane, .task)
        set(\.dayOverviewAwaitsFocus, false)
    }
}
