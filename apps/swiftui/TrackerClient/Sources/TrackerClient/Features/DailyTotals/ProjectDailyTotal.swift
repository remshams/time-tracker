import Foundation

/// One project's time today, or the time of the tasks without a project.
public struct ProjectDailyTotal: Equatable, Sendable {
    public let projectID: String?
    public let seconds: Int

    /// Asks the Rust core for today's totals per project. Empty while no task has a project, because the sidebar then
    /// shows none, and when the core rejects the request.
    static func totals(
        of tasks: [TaskItem], durations: [String: TimeInterval], rules: any WorklogRules
    ) -> [ProjectDailyTotal] {
        guard tasks.contains(where: { $0.projectId != nil }) else { return [] }
        let timed = tasks.compactMap { task -> ProjectTotalsRequest.Entry? in
            guard let duration = durations[task.id], duration > 0 else { return nil }
            return .init(projectId: task.projectId, durationMicroseconds: Int64((duration * 1_000_000).rounded()))
        }
        let answer: ProjectTotalsAnswer? = try? askWorklogRules(rules.projectTotals, ProjectTotalsRequest(tasks: timed))
        return (answer?.totals ?? []).map {
            ProjectDailyTotal(projectID: $0.projectId, seconds: Int($0.durationMicroseconds / 1_000_000))
        }
    }
}

/// The request of `tt_bridge_project_totals`.
struct ProjectTotalsRequest: Codable, Equatable {
    struct Entry: Codable, Equatable {
        let projectId: String?
        let durationMicroseconds: Int64
    }

    let tasks: [Entry]
}

/// The answer of `tt_bridge_project_totals`.
struct ProjectTotalsAnswer: Codable {
    let totals: [ProjectTotalsRequest.Entry]
}
