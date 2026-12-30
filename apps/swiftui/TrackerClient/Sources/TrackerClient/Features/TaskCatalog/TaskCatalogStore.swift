import Foundation
import Observation

/// Holds the task list in the chosen order, the Active or Archived tab, the project filter, each tab's selected task,
/// and the tasks the user selected together, for the whole app.
///
/// When the tab has to choose a task, it chooses one that the filter shows, or none. A selected task stays selected
/// while the tab has it, also when the filter hides it. Several selected tasks last only until some of them are hidden:
/// `TaskGroupStore` deselects those, and a tab change deselects all but the selected task.
///
/// Views read the properties and change the order and tab; `TaskGroupStore` changes the filter, `NavigationStore`
/// changes the selection when it shows a task, `TrackerSync` writes the task list, and `TaskMoveStore` changes the
/// project of tasks that it moved. Whether the window shows the selected task or the day overview belongs to
/// `NavigationStore`. The store lives as long as the app, so a reopened window shows the last selection. Each property
/// is assigned only when its value changes, so an unchanged poll redraws nothing and a change to another task leaves
/// the selected task's readers alone.
@Observable
public final class TaskCatalogStore: ChangeGuardedStore {
    /// The loaded tasks, sorted by `taskOrder`. The sidebar and the menu bar show them in this order.
    public private(set) var tasks: [TaskItem] = []
    public private(set) var taskOrder: TaskOrder
    /// The only project the sidebar shows in both tabs, or `nil` for all. It isn't saved.
    private(set) var filter: ProjectFilter?
    /// The current tab's selected task, also while the day overview hides it, or `nil` while there is none to
    /// choose.
    private(set) var selectedTaskID: String?
    /// The tasks the user selected together in the current tab, `selectedTaskID` among them. Empty unless there are at
    /// least two.
    private(set) var jointlySelectedTaskIDs: Set<String> = []
    public private(set) var tab: TaskTab = .active
    public private(set) var visibleTasks: [TaskItem] = []
    private(set) var selectedTask: TaskItem?
    /// Whether the tasks come from a task list the current connection sent. Before that, an empty list means nothing.
    public private(set) var loaded = false
    /// Whether the tracker confirmed that it has no tasks, active or archived. The window then invites the user to
    /// create the first one; while the list loads or after a failed first load, it doesn't.
    private(set) var isConfirmedEmpty = false
    // Each tab's last selection, restored when the user switches back to that tab.
    @ObservationIgnored private var activeSelection: String?
    @ObservationIgnored private var archivedSelection: String?
    private let orderRepository: (any TaskOrderRepository)?

    /// Starts with the saved order, or the default order without a repository.
    init(orderRepository: (any TaskOrderRepository)? = nil) {
        self.orderRepository = orderRepository
        taskOrder = orderRepository?.load() ?? .newestFirst
    }

    /// Sorts the tasks by `order` and saves it. The selection stays.
    public func setTaskOrder(_ order: TaskOrder) {
        guard taskOrder != order else { return }
        taskOrder = order
        orderRepository?.save(order)
        set(\.tasks, order.sorted(tasks))
        updateDerivedValues()
    }

    /// Changes to the tab and selection of `task`. The reload before a created task shows may have failed. The catalog
    /// then doesn't hold the task, so `task` decides the tab, and that tab selects a task as in `changeTab(_:)`.
    func selectTask(_ task: TaskItem) {
        let confirmed = tasks.first { $0.id == task.id } ?? task
        changeTab(confirmed.archived ? .archived : .active)
        switchSelection(to: task.id)
    }

    /// Switches to `newTab`, which restores its remembered selection, unless the filter hides it, or its first shown
    /// task. Returns whether the tab changed.
    @discardableResult
    public func changeTab(_ newTab: TaskTab) -> Bool {
        guard tab != newTab else { return false }
        tab = newTab
        chooseTask()
        return true
    }

    /// Shows only the filter's project, or all projects when it is `nil`. Without a selected task, the tab selects the
    /// first one it now shows.
    func setFilter(_ newFilter: ProjectFilter?) {
        set(\.filter, newFilter)
        if selectedTaskID == nil { chooseTask() }
    }

    /// Selects only `taskID` in the current tab. Returns whether the selection changed.
    @discardableResult
    func switchSelection(to taskID: String?) -> Bool {
        guard selectedTaskID != taskID || !jointlySelectedTaskIDs.isEmpty, tabHolds(taskID) else { return false }
        set(\.jointlySelectedTaskIDs, [])
        set(\.selectedTaskID, taskID)
        rememberSelection()
        updateDerivedValues()
        return true
    }

    /// Selects those of `taskIDs` that the current tab has. Only one selects just that task, and none leaves just the
    /// selected task. The selected task stays the same while it is among them.
    func selectTogether(_ taskIDs: Set<String>) {
        let held = tasks.map(\.id).filter { taskIDs.contains($0) && tabHolds($0) }
        set(\.jointlySelectedTaskIDs, held.count > 1 ? Set(held) : [])
        guard let first = held.first, !held.contains(where: { $0 == selectedTaskID }) else { return }
        selectedTaskID = first
        rememberSelection()
        updateDerivedValues()
    }

    func rememberRestoredTask(_ taskID: String) {
        guard tasks.contains(where: { $0.id == taskID && !$0.archived }) else { return }
        activeSelection = taskID
    }

    /// Forgets both tabs' selections, the filter and the loaded state for a new connection, which has other projects.
    /// The tab stays.
    func acceptConnection() {
        set(\.loaded, false)
        set(\.filter, nil)
        activeSelection = nil
        archivedSelection = nil
        set(\.jointlySelectedTaskIDs, [])
        set(\.selectedTaskID, nil)
        updateDerivedValues()
    }

    /// Shows the saved moves of `taskIDs` to the project `projectID` even when the next reload fails, so another try
    /// doesn't send them again.
    func acceptMove(of taskIDs: Set<String>, to projectID: String?) {
        set(
            \.tasks,
            tasks.map { task in
                guard taskIDs.contains(task.id) else { return task }
                return TaskItem(
                    id: task.id, name: task.name, archived: task.archived, latestStart: task.latestStart,
                    projectId: projectID)
            })
        updateDerivedValues()
    }

    /// Takes in the tasks of a loaded task list and keeps the selection while it exists in the tab. Returns whether the
    /// history of a selected task that stays selected may have changed: its latest start, or its running worklog before
    /// (`previousActive`) and after (`active`) the update. A new selection isn't reported, because the history observes
    /// the task that `NavigationStore` shows.
    func acceptTaskList(_ newTasks: [TaskItem], previousActive: WorklogItem?, active: WorklogItem?) -> Bool {
        let previousTask = selectedTaskID
        let previousLatest = selectedTask?.latestStart
        set(\.loaded, true)
        set(\.tasks, taskOrder.sorted(newTasks))
        selectTogether(jointlySelectedTaskIDs)
        if tabHolds(selectedTaskID) {
            rememberSelection()
            updateDerivedValues()
        } else {
            chooseTask()
        }
        let selectedActiveChanged =
            (previousActive?.taskId == selectedTaskID || active?.taskId == selectedTaskID)
            && (previousActive?.id != active?.id || previousActive?.start != active?.start)
        return previousTask == selectedTaskID && (previousLatest != selectedTask?.latestStart || selectedActiveChanged)
    }

    /// Selects the tab's remembered task, or else its first, among the tasks that the filter shows.
    private func chooseTask() {
        let shown = tasks.filter { task in
            task.archived == (tab == .archived)
                && (filter == nil || filter == ProjectFilter(projectID: task.projectId))
        }
        let remembered = tab == .active ? activeSelection : archivedSelection
        set(\.jointlySelectedTaskIDs, [])
        set(\.selectedTaskID, (shown.first { $0.id == remembered } ?? shown.first)?.id)
        rememberSelection()
        updateDerivedValues()
    }

    private func tabHolds(_ taskID: String?) -> Bool {
        tasks.contains { $0.id == taskID && $0.archived == (tab == .archived) }
    }

    private func rememberSelection() {
        if tab == .active { activeSelection = selectedTaskID } else { archivedSelection = selectedTaskID }
    }

    private func updateDerivedValues() {
        set(\.visibleTasks, tasks.filter { $0.archived == (tab == .archived) })
        set(\.selectedTask, tasks.first { $0.id == selectedTaskID })
        set(\.isConfirmedEmpty, loaded && tasks.isEmpty)
    }
}
