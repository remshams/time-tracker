import SwiftUI
import TrackerClient

struct WorklogMoveSheet: View {
    @Environment(WorklogMoveStore.self) private var move

    var body: some View {
        DialogSheet(
            title: "Move worklog", message: move.sourceTaskName, systemImage: "arrow.right.arrow.left",
            tint: .task(id: move.original?.taskId), width: DialogSize.wideWidth, error: move.error,
            errorIdentifier: "worklog-move.error", isBusy: move.isSubmitting
        ) {
            if let original = move.original, let start = parseTimestamp(original.start) {
                DialogSection {
                    WorklogSpanPanel(start: start, end: parseTimestamp(original.end), taskID: original.taskId)
                } footer: {
                    if original.end == nil {
                        Label("The timer will keep running on the destination task.", systemImage: "timer")
                    }
                }
            }

            WorklogDestinationPicker(
                identifier: "worklog-move",
                query: Binding(get: { move.query }, set: { move.setQuery($0) }),
                selection: Binding(
                    get: { move.selectedTaskID },
                    set: { if let taskID = $0 { move.select(taskID: taskID) } }),
                candidates: move.candidates, isSearching: move.isSearching, isEnabled: move.canEdit,
                moveSelection: { move.moveSelection(by: $0) }, submit: { move.submit() },
                reload: move.error != nil && move.canEdit ? { move.retryCandidates() } : nil)
        } status: {
            DelayedProgressIndicator(
                isBusy: move.isSubmitting, title: "Moving worklog...",
                identifier: "worklog-move.submit-progress")
        } actions: {
            Button("Cancel") { move.cancel() }
                .accessibilityIdentifier("worklog-move.cancel")
                .keyboardShortcut(.cancelAction)
                .disabled(move.isSubmitting)
            Button("Move") { move.submit() }
                .accessibilityIdentifier("worklog-move.confirm")
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .disabled(!move.canSubmit)
        }
    }
}
