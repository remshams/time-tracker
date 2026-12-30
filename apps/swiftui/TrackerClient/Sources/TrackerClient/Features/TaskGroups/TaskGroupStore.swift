import Foundation
import Observation

/// Groups the sidebar's tasks by project, holds which groups are collapsed and turns the project filter on and off, for
/// the whole app.
///
/// The tasks come from `TaskCatalogStore` and the projects from `ProjectStore`. The collapsed groups are saved on this
/// Mac and apply to both tabs. The IDs of another connection's projects stay saved, so switching back restores them.
/// `TaskCatalogStore` holds the filter, because it selects only tasks that the filter shows. Collapsing a group and
/// changing the filter deselect the tasks they hide from several selected ones.
@Observable
public final class TaskGroupStore {
    /// The only project the sidebar shows, or `nil` for all.
    public var filter: ProjectFilter? { catalog.filter }
    private var collapsed: Set<String>
    private let catalog: TaskCatalogStore
    private let projects: ProjectStore
    private let repository: (any CollapsedGroupsRepository)?

    init(catalog: TaskCatalogStore, projects: ProjectStore, repository: (any CollapsedGroupsRepository)? = nil) {
        self.catalog = catalog
        self.projects = projects
        self.repository = repository
        collapsed = repository?.load() ?? []
    }

    /// The current tab's groups: the project tracked last comes first, projects that were never tracked follow by
    /// name, and the tasks without a project come last. The Active tab also has the groups without tasks, so that
    /// tasks can move there. With a filter, there is only its group, also without tasks. Empty without any project, and
    /// the sidebar then shows one plain list.
    public var groups: [TaskGroup] {
        guard !projects.projects.isEmpty else { return [] }
        let groups = byProject(catalog.visibleTasks).map { group($0.project, tasks: $0.tasks) }
        if let filter { return groups.filter { $0.project?.id == filter.projectID } }
        return groups.filter { !$0.tasks.isEmpty || catalog.tab == .active && $0.takesTasks }
    }

    /// The tasks whose rows the sidebar shows, from top to bottom.
    var shownTasks: [TaskItem] {
        let groups = groups
        return groups.isEmpty ? catalog.visibleTasks : groups.flatMap(\.visibleTasks)
    }

    /// `tasks` by project in the sidebar's order, the tasks without a project last. Every project is there, also
    /// without tasks, and each one's tasks keep their order.
    func byProject(_ tasks: [TaskItem]) -> [(project: ProjectItem?, tasks: [TaskItem])] {
        let tasks = Dictionary(grouping: tasks, by: \.projectId)
        return (projectsByLatestStart() + [nil]).map { ($0, tasks[$0?.id] ?? []) }
    }

    /// Collapses or expands `group`, if it can collapse.
    public func toggle(_ group: TaskGroup) {
        guard group.canCollapse else { return }
        update(collapsed.symmetricDifference([group.id]))
        deselectHiddenTasks()
    }

    public func expandAll() { update(collapsed.subtracting(groups.map(\.id))) }

    public func collapseAll() {
        update(collapsed.union(groups.filter(\.canCollapse).map(\.id)))
        deselectHiddenTasks()
    }

    /// Shows only the filter's project, or all projects when it is `nil`.
    public func show(only filter: ProjectFilter?) {
        catalog.setFilter(filter)
        deselectHiddenTasks()
    }

    /// Expands the group of the project `projectID`, or of the tasks without a project when it is `nil`, and turns off
    /// a filter that hides it, so a task that was just shown, moved or created is visible.
    func expand(projectID: String?) { expand(projectIDs: [projectID]) }

    /// Expands the groups of `projectIDs` like `expand(projectID:)`. The groups expand before the filter turns off, so
    /// their selected tasks don't count as hidden.
    func expand(projectIDs: Set<String?>) {
        update(collapsed.subtracting(projectIDs.map(TaskGroup.id(projectID:))))
        for projectID in projectIDs { clearFilter(hiding: projectID) }
    }

    /// Turns off a filter that hides the tasks of the project `projectID`, because the user started one of them.
    func clearFilter(hiding projectID: String?) {
        if let filter, filter.projectID != projectID { show(only: nil) }
    }

    /// Deselects the hidden ones of the tasks selected together. One task selected alone stays selected.
    private func deselectHiddenTasks() {
        catalog.selectTogether(catalog.jointlySelectedTaskIDs.intersection(shownTasks.map(\.id)))
    }

    private func update(_ groups: Set<String>) {
        guard groups != collapsed else { return }
        collapsed = groups
        repository?.save(groups)
    }

    private func group(_ project: ProjectItem?, tasks: [TaskItem]) -> TaskGroup {
        let canCollapse = filter == nil && !tasks.isEmpty
        return TaskGroup(
            project: project, tasks: tasks, canCollapse: canCollapse,
            isCollapsed: canCollapse && collapsed.contains(TaskGroup.id(projectID: project?.id)),
            offersNewTask: catalog.tab == .active && project?.takesTasks == true)
    }

    /// Every project, the one tracked last first. Active and archived tasks count, so a project has the same place in
    /// both tabs.
    func projectsByLatestStart() -> [ProjectItem] {
        var latest: [String: Date] = [:]
        for task in catalog.tasks {
            guard let projectID = task.projectId, let start = parseTimestamp(task.latestStart) else { continue }
            latest[projectID] = max(latest[projectID] ?? start, start)
        }
        // `ProjectStore` sorts by name, and the offset keeps that order among equals.
        return projects.projects.enumerated().sorted { left, right in
            let leftStart = latest[left.element.id] ?? .distantPast
            let rightStart = latest[right.element.id] ?? .distantPast
            return (rightStart, left.offset) < (leftStart, right.offset)
        }.map(\.element)
    }
}
