import Foundation

/// The parts of today's total that belong to one project, as the sidebar's bar groups them.
public struct DailyTotalShareGroup: Equatable, Sendable {
    /// `nil` for the tasks without a project.
    public let projectID: String?
    /// The project's time today in whole seconds. It can exceed the sum of the shares, which each round down.
    public let seconds: Int
    public let shares: [DailyTotalShare]

    /// Groups the tasks' shares in the order of `totals`. A project whose tasks each have less than a second is left out.
    static func groups(
        of tasks: [TaskItem], durations: [String: TimeInterval], totals: [ProjectDailyTotal]
    ) -> [DailyTotalShareGroup] {
        let shares = Dictionary(
            grouping: DailyTotalShare.shares(of: tasks, durations: durations), by: \.projectID)
        return totals.compactMap { total in
            shares[total.projectID].map {
                DailyTotalShareGroup(projectID: total.projectID, seconds: total.seconds, shares: $0)
            }
        }
    }
}

/// One task's part of today's total, as the sidebar's bar shows it.
public struct DailyTotalShare: Equatable, Sendable, Identifiable {
    public let taskID: String
    public let name: String
    /// `nil` without a project.
    public let projectID: String?
    /// The task's time today in whole seconds.
    public let seconds: Int
    /// The task's part of the time of all shares, from 0 to 1.
    public let fraction: Double

    public var id: String { taskID }

    /// The fraction as a whole percentage, such as 33.
    public var percent: Int { Int((fraction * 100).rounded()) }

    /// The segment's VoiceOver label, such as "Code review, Acme, 1 hour, 4 minutes, 33 percent".
    public func accessibilityLabel(projectName: String?) -> String {
        let names = [name, projectName].compactMap(\.self).joined(separator: ", ")
        return "\(names), \(spokenDuration(seconds)), \(percent) percent"
    }

    /// One share for each task with at least a second today, largest first, then by name. Tasks without a duration
    /// are left out, so the shares are empty while today's totals are unavailable.
    static func shares(of tasks: [TaskItem], durations: [String: TimeInterval]) -> [DailyTotalShare] {
        let timed = tasks.compactMap { task -> (TaskItem, Int)? in
            guard let seconds = durations[task.id].map(wholeSeconds), seconds > 0 else { return nil }
            return (task, seconds)
        }
        let sum = Double(timed.reduce(0) { $0 + $1.1 })
        let shares = timed.map {
            DailyTotalShare(
                taskID: $0.id, name: $0.name, projectID: $0.projectId, seconds: $1, fraction: Double($1) / sum)
        }
        return shares.sorted { ($1.seconds, $0.name, $0.taskID) < ($0.seconds, $1.name, $1.taskID) }
    }
}
