import Foundation

/// The projects that the sidebar names under today's bar: those with the most time, and always the filtered one.
public struct TodayProjects: Equatable {
    public struct Entry: Equatable, Identifiable {
        /// `nil` for the tasks without a project.
        public let projectID: String?
        public let name: String
        /// The time today in whole seconds, or `nil` without any.
        public let seconds: Int?
        /// Whether the sidebar shows only this project.
        public let isFiltered: Bool

        public var id: String { TaskGroup.id(projectID: projectID) }

        /// What VoiceOver reads, such as "Acme, 1 hour, 4 minutes".
        public var accessibilityLabel: String { seconds.map { "\(name), \(spokenDuration($0))" } ?? name }
    }

    public let entries: [Entry]
    /// How many other projects have time today.
    public let others: Int

    /// Names the first `limit` of `groups`. A filtered project that isn't among them takes the last place.
    public init(groups: [DailyTotalShareGroup], projects: [ProjectItem], filter: ProjectFilter?, limit: Int) {
        var named = groups.prefix(limit).map { ($0.projectID, Optional($0.seconds)) }
        if let filter, !named.contains(where: { $0.0 == filter.projectID }) {
            named = Array(named.prefix(limit - 1))
            named.append((filter.projectID, groups.first { $0.projectID == filter.projectID }?.seconds))
        }
        entries = named.map { projectID, seconds in
            Entry(
                projectID: projectID, name: projects.first { $0.id == projectID }?.name ?? "No project",
                seconds: seconds, isFiltered: filter == ProjectFilter(projectID: projectID))
        }
        others = groups.count - named.count { $0.1 != nil }
    }
}
