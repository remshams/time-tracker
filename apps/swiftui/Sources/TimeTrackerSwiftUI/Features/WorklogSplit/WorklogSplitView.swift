import SwiftUI
import TrackerClient

struct WorklogSplitSheet: View {
    @Environment(WorklogSplitStore.self) private var split
    @State private var hasPendingInput = false

    var body: some View {
        DialogSheet(
            title: "Split worklog", message: split.taskName, systemImage: "scissors",
            tint: .task(id: split.original?.taskId), width: DialogSize.wideWidth, error: split.error,
            errorIdentifier: "worklog-split.error", isBusy: split.isSubmitting
        ) {
            DialogSection {
                LabeledContent {
                    DialogDatePicker(
                        title: "Split at",
                        selection: Binding(get: { split.splitAt }, set: { split.setSplitAt($0) }),
                        hasPendingInput: $hasPendingInput, submit: submit
                    )
                    .accessibilityIdentifier("worklog-split.time")
                } label: {
                    VStack(alignment: .leading, spacing: Spacing.xxSmall) {
                        // The date picker speaks its own label, so VoiceOver reads this one only once.
                        Text("Split at").accessibilityHidden(true)
                        if let original = split.original, let start = parseTimestamp(original.start) {
                            WorklogSplitOriginal(start: start, end: parseTimestamp(original.end))
                        }
                    }
                }
            } footer: {
                if let message = split.validationMessage {
                    Label(message, systemImage: "exclamationmark.circle")
                        .accessibilityIdentifier("worklog-split.validation")
                }
                if split.original?.end == nil {
                    Label(
                        split.movesHalf && split.movedHalf == .later
                            ? "The timer will keep running on the destination task."
                            : "The timer will keep running on the later half.",
                        systemImage: "timer")
                }
            }
            .disabled(!split.canEdit)

            if let preview = split.preview {
                DialogSection {
                    WorklogSplitHalfRow(half: .earlier, preview: preview.earlier, timezone: split.timezone)
                    WorklogSplitHalfRow(half: .later, preview: preview.later, timezone: split.timezone)
                }
            }

            WorklogSplitMoveSection()
        } status: {
            DelayedProgressIndicator(
                isBusy: split.isSubmitting, title: "Splitting worklog...",
                identifier: "worklog-split.submit-progress")
        } actions: {
            Button("Cancel") { split.cancel() }
                .accessibilityIdentifier("worklog-split.cancel")
                .keyboardShortcut(.cancelAction)
                .disabled(split.isSubmitting)
            Button("Split", action: submit)
                .accessibilityIdentifier("worklog-split.confirm")
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .disabled(!split.canSubmit && !(hasPendingInput && split.canEdit))
        }
        .environment(\.timeZone, split.timezone)
    }

    private func submit() {
        DialogDatePicker.commitPendingInput()
        hasPendingInput = false
        split.submit()
    }
}

/// The worklog being split, as its day and time range under the split time. The sheet has no span bar, because the
/// halves and the destination list already fill the sheet's height.
private struct WorklogSplitOriginal: View {
    let start: Date
    /// `nil` while the worklog runs.
    let end: Date?
    @Environment(\.timeZone) private var timeZone

    var body: some View {
        var calendar = Calendar.autoupdatingCurrent
        calendar.timeZone = timeZone
        let span = WorklogSpan(start: start, end: end, now: .now, calendar: calendar)
        return Text("\(span.day), \(span.range)")
            .font(TextRole.detail)
            .monospacedDigit()
            .foregroundStyle(.secondary)
            .lineLimit(2)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// One half of the preview on one line: which half, its times, the task it belongs to and its duration. VoiceOver
/// reads them as one line.
private struct WorklogSplitHalfRow: View {
    let half: WorklogSplitHalf
    let preview: WorklogSplitHalfPreview
    let timezone: TimeZone

    private var range: String {
        let style = Date.FormatStyle(date: .omitted, time: .shortened, timeZone: timezone)
        return "\(preview.start.formatted(style)) to \(preview.end?.formatted(style) ?? "Running")"
    }

    private var taskName: String { preview.taskName ?? "No task selected" }

    var body: some View {
        HStack(spacing: Spacing.medium) {
            Text(half.title)
                .frame(width: WorklogSplitLayout.halfTitleWidth, alignment: .leading)
            Text(taskName)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
                .help("\(taskName), \(range)")
            Spacer(minLength: Spacing.small)
            Text(range)
                .font(TextRole.detail)
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .fixedSize()
            DurationLabel(duration: preview.duration)
                .font(TextRole.duration(.body))
                .fixedSize()
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(half.title), \(range), \(taskName), \(spokenDuration(preview.seconds))")
        .accessibilityIdentifier("worklog-split.preview.\(half.rawValue)")
    }
}

/// Fixed sizes of the Split sheet, in points. They keep the sheet inside the smallest window that the native UI tests
/// get, which is 674 points high.
private enum WorklogSplitLayout {
    /// Wide enough for "Earlier", so both halves start their task names at the same place.
    static let halfTitleWidth: CGFloat = 52
    /// Three rows of the destination list.
    static let destinationsHeight: CGFloat = 72
}

/// The optional move of one half: the switch, the half to move and the destination search.
private struct WorklogSplitMoveSection: View {
    @Environment(WorklogSplitStore.self) private var split

    var body: some View {
        DialogSection {
            // The half to move sits beside the switch, so turning the move on doesn't add a row.
            LabeledContent("Move one half to another task") {
                HStack(spacing: Spacing.medium) {
                    if split.movesHalf {
                        Picker(
                            "Half to move",
                            selection: Binding(get: { split.movedHalf }, set: { split.setMovedHalf($0) })
                        ) {
                            ForEach(WorklogSplitHalf.allCases) { half in
                                Text(half.title).tag(half)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.segmented)
                        .fixedSize()
                        .accessibilityIdentifier("worklog-split.half")
                    }
                    Toggle(
                        "Move one half to another task",
                        isOn: Binding(get: { split.movesHalf }, set: { split.setMovesHalf($0) })
                    )
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .accessibilityIdentifier("worklog-split.move")
                }
            }
        }
        .disabled(!split.canEdit)

        if split.movesHalf {
            WorklogDestinationPicker(
                identifier: "worklog-split",
                query: Binding(get: { split.query }, set: { split.setQuery($0) }),
                selection: Binding(
                    get: { split.selectedTaskID },
                    set: { if let taskID = $0 { split.select(taskID: taskID) } }),
                candidates: split.candidates, isSearching: split.isSearching, isEnabled: split.canEdit,
                resultsHeight: WorklogSplitLayout.destinationsHeight, moveSelection: { split.moveSelection(by: $0) },
                submit: { split.submit() },
                reload: split.searchError != nil && split.canEdit ? { split.retryCandidates() } : nil)

            if let searchError = split.searchError {
                Label(searchError, systemImage: "exclamationmark.triangle.fill")
                    .accessibilityIdentifier("worklog-split.search-error")
                    .font(TextRole.detail)
                    .foregroundStyle(ColorRole.error)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                    .padding(.horizontal, Spacing.medium)
            }
        }
    }
}

extension WorklogSplitHalf {
    fileprivate var title: String {
        switch self {
        case .earlier: return "Earlier"
        case .later: return "Later"
        }
    }
}
