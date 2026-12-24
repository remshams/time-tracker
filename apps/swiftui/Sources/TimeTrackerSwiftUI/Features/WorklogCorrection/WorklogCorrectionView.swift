import SwiftUI
import TrackerClient

struct WorklogCorrectionSheet: View {
    @Environment(WorklogCorrectionStore.self) private var correction
    @State private var hasPendingInput = false

    var body: some View {
        let taskID = correction.original?.taskId
        DialogSheet(
            title: "Edit worklog", message: correction.taskName, systemImage: "clock", tint: .task(id: taskID),
            width: DialogSize.wideWidth, hasBoxes: false, error: correction.error,
            errorIdentifier: "worklog-correction.error", isBusy: correction.isSubmitting
        ) {
            if let taskID {
                WorklogSpanPanel(
                    start: correction.start, end: correction.end, taskID: taskID,
                    durationIdentifier: "worklog-correction.duration", previewSeconds: correction.durationSeconds)
            }

            Group {
                DialogRow("Start") {
                    DialogDatePicker(
                        title: "Start",
                        selection: Binding(get: { correction.start }, set: { correction.setStart($0) }),
                        hasPendingInput: $hasPendingInput, submit: save
                    )
                    .accessibilityIdentifier("worklog-correction.start")
                }
                DialogRow("End") {
                    if correction.end != nil {
                        DialogDatePicker(
                            title: "End",
                            selection: Binding(
                                get: { correction.end ?? correction.start }, set: { correction.setEnd($0) }),
                            hasPendingInput: $hasPendingInput, submit: save
                        )
                        .accessibilityIdentifier("worklog-correction.end")
                    } else {
                        Label("Still running", systemImage: "timer")
                            .foregroundStyle(.secondary)
                            .accessibilityLabel("End, still running")
                    }
                }
            }
            .disabled(!correction.canEdit)
        } status: {
            DelayedProgressIndicator(
                isBusy: correction.isSubmitting, title: "Saving worklog...",
                identifier: "worklog-correction.progress")
        } actions: {
            Button("Cancel") { correction.cancel() }
                .accessibilityIdentifier("worklog-correction.cancel")
                .keyboardShortcut(.cancelAction)
                .disabled(correction.isSubmitting)
            Button("Save", action: save)
                .accessibilityIdentifier("worklog-correction.save")
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .disabled(!correction.canSubmit && !(hasPendingInput && correction.canEdit))
        }
        .environment(\.timeZone, correction.timezone)
    }

    private func save() {
        DialogDatePicker.commitPendingInput()
        hasPendingInput = false
        correction.submit()
    }
}
