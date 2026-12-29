import Foundation
import Observation

/// Groups the sidebar's tasks by project and holds which groups are collapsed, for the whole app.
///
/// The tasks come from `TaskCatalogStore` and the projects from `ProjectStore`. The collapsed groups are saved on this
/// Mac and apply to both tabs. The IDs of another connection's projects stay saved, so switching back restores them.
@Observable
public final class TaskGroupStore {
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
    /// name, and the tasks without a project come last. The Active tab also has the projects without tasks. Empty
    /// without any project, and the sidebar then shows one plain list.
    public var groups: [TaskGroup] {
        guard !projects.projects.isEmpty else { return [] }
        let isActiveTab = catalog.tab == .active
        let tasks = Dictionary(grouping: catalog.visibleTasks, by: \.projectId)
        var groups = projectsByLatestStart().compactMap { project -> TaskGroup? in
            let own = tasks[project.id] ?? []
            let offersNewTask = isActiveTab && project.takesTasks
            return offersNewTask || !own.isEmpty ? group(project, tasks: own, offersNewTask: offersNewTask) : nil
        }
        if let own = tasks[nil] { groups.append(group(nil, tasks: own, offersNewTask: false)) }
        return groups
    }

    /// Collapses or expands `group`. Does nothing for a group without tasks.
    public func toggle(_ group: TaskGroup) {
        guard !group.tasks.isEmpty else { return }
        update(collapsed.symmetricDifference([group.id]))
    }

    public func expandAll() { update(collapsed.subtracting(groups.map(\.id))) }

    public func collapseAll() { update(collapsed.union(groups.filter { !$0.tasks.isEmpty }.map(\.id))) }

    /// Expands the group of the project `projectID`, or of the tasks without a project when it is `nil`, so a task that
    /// was just shown, moved or created is visible.
    func expand(projectID: String?) { update(collapsed.subtracting([TaskGroup.id(projectID: projectID)])) }

    private func update(_ groups: Set<String>) {
        guard groups != collapsed else { return }
        collapsed = groups
        repository?.save(groups)
    }

    private func group(_ project: ProjectItem?, tasks: [TaskItem], offersNewTask: Bool) -> TaskGroup {
        TaskGroup(
            project: project, tasks: tasks,
            isCollapsed: !tasks.isEmpty && collapsed.contains(TaskGroup.id(projectID: project?.id)),
            offersNewTask: offersNewTask)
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
