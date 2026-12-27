import Foundation

/// One project's time today, or the time of the tasks without a project.
public struct ProjectDailyTotal: Equatable, Sendable {
    public let projectID: String?
    public let seconds: Int

    /// Asks the Rust core for today's totals per project. Empty without time today and when the core rejects
    /// the request.
    static func totals(
        of tasks: [TaskItem], durations: [String: TimeInterval], rules: any WorklogRules
    ) -> [ProjectDailyTotal] {
        let timed = tasks.compactMap { task -> ProjectTotalsRequest.Entry? in
            guard let duration = durations[task.id], duration > 0 else { return nil }
            return .init(projectId: task.projectId, durationMicroseconds: Int64((duration * 1_000_000).rounded()))
        }
        guard !timed.isEmpty else { return [] }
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
