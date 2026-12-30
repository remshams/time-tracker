import Foundation
import Observation

/// A task that a dialog can move worklog time to.
public struct WorklogDestination: Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String
    /// `nil` for a task without a project.
    public let projectName: String?
}

/// Destinations that stand together in the list: a project's tasks, the tasks without a project, or the whole list.
public struct WorklogDestinationGroup: Identifiable, Equatable, Sendable {
    /// The project's group ID, or `matches` for a list without headings.
    public let id: String
    /// The project's name or "No project" above the tasks, or `nil` for a list without headings.
    public let heading: String?
    public let destinations: [WorklogDestination]
}

/// The destination search of a dialog that moves worklog time: the query, the matching tasks and the selection.
///
/// The search also finds tasks through their project's name. Without a query, the tasks stand below their projects in
/// the sidebar's order. A query gives one list with the best match first, so the selected first task is the likeliest.
///
/// The dialog's store owns one instance and decides when the dialog accepts edits. Every call that starts a search
/// passes `sourceTaskID`, the task the worklog leaves, which never appears among its own destinations. A newer search
/// and `dropReplies`, which the store calls when the dialog closes, drop the reply of a running search.
@Observable
final class WorklogDestinationSearch {
    private(set) var query = ""
    /// The tasks that the last finished search found, by project or in one part. The order stays until the next search,
    /// so no row moves under the pointer while another task starts.
    private var found: [(projectID: String?, taskIDs: [String])] = []
    /// Whether `found` has a part for each project.
    private var listsByProject = false
    private var chosenTaskID: String?
    /// `nil` too when the catalog lost the task, as after a connection change.
    var selectedTaskID: String? { catalog.tasks.contains { $0.id == chosenTaskID } ? chosenTaskID : nil }
    private(set) var isSearching = false
    /// Why the last search failed, or `nil` while it hasn't.
    private(set) var error: String?
    private let searches = LatestRequest()

    private let client: any TrackerClient
    private let catalog: TaskCatalogStore
    private let projects: ProjectStore
    private let taskGroups: TaskGroupStore

    init(client: any TrackerClient, catalog: TaskCatalogStore, projects: ProjectStore, groups: TaskGroupStore) {
        self.client = client
        self.catalog = catalog
        self.projects = projects
        taskGroups = groups
    }

    /// The found tasks with their current names and projects.
    var groups: [WorklogDestinationGroup] {
        let tasks = tasksByID()
        return found.map { part in
            WorklogDestinationGroup(
                id: listsByProject ? TaskGroup.id(projectID: part.projectID) : "matches",
                heading: listsByProject ? projects.name(projectID: part.projectID) ?? "No project" : nil,
                destinations: part.taskIDs.compactMap { tasks[$0] }.map {
                    WorklogDestination(id: $0.id, name: $0.name, projectName: projects.name(projectID: $0.projectId))
                })
        }.filter { !$0.destinations.isEmpty }
    }

    /// The matching tasks in the order the list shows them.
    private var candidates: [WorklogDestination] { groups.flatMap(\.destinations) }

    /// Clears the search. A dialog opens only while closed, and closing already dropped the running search's reply.
    func reset() {
        query = ""
        found = []
        chosenTaskID = nil
        isSearching = false
        error = nil
    }

    /// Drops the reply of a running search and keeps the content, which a closing sheet still shows.
    func dropReplies() {
        searches.reset()
    }

    /// Whether `value` replaced the query and started a search.
    func setQuery(_ value: String, sourceTaskID: String) -> Bool {
        guard value != query else { return false }
        query = value
        start(sourceTaskID: sourceTaskID)
        return true
    }

    /// Searches the destinations for the current query.
    func start(sourceTaskID: String) {
        chosenTaskID = nil
        error = nil
        isSearching = true
        let text = text
        searches.start({ [client] in try await client.searchTasks(query: text, project: .any) }) {
            [weak self] outcome in self?.finish(outcome, sourceTaskID: sourceTaskID)
        }
    }

    /// Whether `taskID` became the selection. A running search has no selection yet.
    func select(taskID: String) -> Bool {
        guard !isSearching, candidates.contains(where: { $0.id == taskID }) else { return false }
        chosenTaskID = taskID
        return true
    }

    /// Whether the selection moved. Without a selection, the first candidate moves by `offset` from the start.
    func moveSelection(by offset: Int) -> Bool {
        let candidates = candidates
        guard !isSearching, !candidates.isEmpty else { return false }
        let index = candidates.firstIndex { $0.id == selectedTaskID } ?? 0
        chosenTaskID = candidates[min(max(index + offset, 0), candidates.count - 1)].id
        return true
    }

    /// The query as the search gets it. The core would look for a surrounding space in the tasks' names.
    private var text: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func finish(_ outcome: Result<[String], any Error>, sourceTaskID: String) {
        isSearching = false
        switch outcome {
        case .success(let values):
            let tasks = tasksByID()
            let matches = values.filter { $0 != sourceTaskID }.compactMap { tasks[$0] }
            listsByProject = text.isEmpty && !projects.projects.isEmpty
            found =
                listsByProject
                ? taskGroups.byProject(matches).map { ($0.project?.id, $0.tasks.map(\.id)) }
                : [(nil, matches.map(\.id))]
            chosenTaskID = candidates.first?.id
        case .failure(let failure):
            found = []
            error = failure.localizedDescription
        }
    }

    private func tasksByID() -> [String: TaskItem] {
        Dictionary(catalog.tasks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }
}
