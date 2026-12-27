import Foundation

public struct TrackerMenuValues: Equatable, Sendable {
    public let elapsedText: DurationLineText?
    public let totalText: DurationLineText
    public let taskDurationTexts: [String: DurationLineText]
    /// The times of the menu's project rows, in their order.
    public let projectDurationTexts: [DurationLineText]
    public let totalsExplanation: String

    init(_ inputs: TrackerMenuInputs, content: TrackerMenuContent) {
        let sameConnection = inputs.connectionSettings == content.connectionSettings
        if sameConnection, let worklogID = content.activeWorklogID, inputs.active?.id == worklogID {
            elapsedText = inputs.elapsedText
        } else {
            elapsedText = nil
        }
        totalText = sameConnection ? inputs.dayTotalText : DurationLineText(placeholder: "Unavailable")
        taskDurationTexts = Dictionary(
            uniqueKeysWithValues: content.todayTasks.map {
                ($0.id, Self.taskDurationText(inputs, taskID: $0.id, sameConnection: sameConnection))
            })
        projectDurationTexts = content.projects.map {
            sameConnection ? inputs.durationText(projectID: $0.projectID) : DurationLineText(placeholder: "-")
        }
        totalsExplanation =
            sameConnection
            ? inputs.totalsExplanation
            : "The connection changed. Reopen the menu to see the current tracker."
    }

    private static func taskDurationText(
        _ inputs: TrackerMenuInputs, taskID: String, sameConnection: Bool
    ) -> DurationLineText {
        sameConnection ? inputs.durationText(taskID: taskID) : DurationLineText(placeholder: "-")
    }
}
