import Foundation
import Observation

/// Holds the task list in the chosen order, the Active or Archived tab, and each tab's selected task for the whole app.
///
/// Views read the properties and change the order and tab; `NavigationStore` changes the selection when it shows a
/// task, and `TrackerSync` writes the task list. Whether the window shows the selected task or the day overview
/// belongs to `NavigationStore`. The store lives as long as the app, so a reopened window shows the last selection.
/// Each property is assigned only when its value changes, so an unchanged poll redraws nothing and a change to another
/// task leaves the selected task's readers alone.
@Observable
public final class TaskCatalogStore: ChangeGuardedStore {
    /// The loaded tasks, sorted by `taskOrder`. The sidebar and the menu bar show them in this order.
    public private(set) var tasks: [TaskItem] = []
    public private(set) var taskOrder: TaskOrder
    /// The current tab's selected task, also while the day overview hides it, or `nil` while the tab has none.
    private(set) var selectedTaskID: String?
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

    /// Switches to `newTab`, which restores its remembered selection or its first task.
    public func changeTab(_ newTab: TaskTab) { switchTab(to: newTab) }

    /// Changes to the tab and selection of `task`. The reload before a created task shows may have failed. The catalog
    /// then doesn't hold the task, so `task` decides the tab, and that tab restores its remembered selection or its
    /// first task.
    func selectTask(_ task: TaskItem) {
        let confirmed = tasks.first { $0.id == task.id } ?? task
        switchTab(to: confirmed.archived ? .archived : .active)
        switchSelection(to: task.id)
    }

    /// Changes the tab. Returns whether the tab changed.
    @discardableResult
    func switchTab(to newTab: TaskTab) -> Bool {
        guard tab != newTab else { return false }
        tab = newTab
        set(\.selectedTaskID, selection(for: newTab) ?? firstTaskID(in: newTab))
        rememberSelection()
        updateDerivedValues()
        return true
    }

    /// Selects `taskID` in the current tab. Returns whether the selection changed.
    @discardableResult
    func switchSelection(to taskID: String?) -> Bool {
        guard let taskID, matchingTaskID(taskID, in: tab) != nil, selectedTaskID != taskID else { return false }
        selectedTaskID = taskID
        rememberSelection()
        updateDerivedValues()
        return true
    }

    func rememberRestoredTask(_ taskID: String) {
        guard tasks.contains(where: { $0.id == taskID && !$0.archived }) else { return }
        activeSelection = taskID
    }

    /// Forgets both tabs' selections and the loaded state for a new connection. The tab stays.
    func acceptConnection() {
        set(\.loaded, false)
        activeSelection = nil
        archivedSelection = nil
        set(\.selectedTaskID, nil)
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
        if selectedTaskID.flatMap({ matchingTaskID($0, in: tab) }) == nil {
            set(\.selectedTaskID, firstTaskID(in: tab))
        }
        rememberSelection()
        updateDerivedValues()
        let selectedActiveChanged =
            (previousActive?.taskId == selectedTaskID || active?.taskId == selectedTaskID)
            && (previousActive?.id != active?.id || previousActive?.start != active?.start)
        return previousTask == selectedTaskID && (previousLatest != selectedTask?.latestStart || selectedActiveChanged)
    }

    private func selection(for tab: TaskTab) -> String? {
        let saved = tab == .active ? activeSelection : archivedSelection
        guard let saved else { return nil }
        return matchingTaskID(saved, in: tab)
    }

    private func matchingTaskID(_ id: String, in tab: TaskTab) -> String? {
        for task in tasks {
            if task.id == id && task.archived == (tab == .archived) { return task.id }
        }
        return nil
    }

    private func firstTaskID(in tab: TaskTab) -> String? {
        tasks.first { $0.archived == (tab == .archived) }?.id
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
