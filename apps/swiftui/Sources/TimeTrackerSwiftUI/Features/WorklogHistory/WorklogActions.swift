import SwiftUI
import TrackerClient

/// What the user can do with one worklog. Each action opens its dialog.
enum WorklogAction {
    case editTimes
    case move
    case split
    case delete

    var title: String {
        switch self {
        case .editTimes: "Edit times..."
        case .move: "Move to task..."
        case .split: "Split..."
        case .delete: "Delete..."
        }
    }

    var systemImage: String {
        switch self {
        case .editTimes: "clock.arrow.2.circlepath"
        case .move: "arrow.turn.up.right"
        case .split: "scissors"
        case .delete: "trash"
        }
    }

    var identifier: String {
        switch self {
        case .editTimes: "edit-times"
        case .move: "move"
        case .split: "split"
        case .delete: "delete"
        }
    }
}

/// The four actions of one worklog as buttons, with a divider before Delete. The history rows, the day overview's
/// inspectors and its blocks draw them with their own labels. The dialogs get the whole worklog with its uncut times,
/// which their writes expect.
struct WorklogActions<ActionLabel: View>: View {
    let worklog: WorklogItem
    let identifierPrefix: String
    @ViewBuilder let label: (WorklogAction) -> ActionLabel
    @Environment(WorklogCorrectionStore.self) private var correction
    @Environment(WorklogMoveStore.self) private var move
    @Environment(WorklogSplitStore.self) private var split
    @Environment(WorklogDeletionStore.self) private var deletion

    var body: some View {
        button(.editTimes)
        button(.move)
        button(.split)
        Divider()
        button(.delete)
    }

    private func button(_ action: WorklogAction) -> some View {
        Button(role: action == .delete ? .destructive : nil) {
            perform(action)
        } label: {
            label(action)
        }
        .disabled(!canPerform(action))
        .help(action.title)
        .accessibilityLabel(action.title)
        .accessibilityIdentifier("\(identifierPrefix).\(action.identifier)")
    }

    private func canPerform(_ action: WorklogAction) -> Bool {
        switch action {
        case .editTimes: correction.canOpen
        case .move: move.canOpen
        case .split: split.canOpen
        // Running worklogs cannot be deleted. Stop the timer first.
        case .delete: deletion.canOpen && worklog.end != nil
        }
    }

    private func perform(_ action: WorklogAction) {
        switch action {
        case .editTimes: correction.open(worklog: worklog)
        case .move: move.open(worklog: worklog)
        case .split: split.open(worklog: worklog)
        case .delete: deletion.open(worklog: worklog)
        }
    }
}
