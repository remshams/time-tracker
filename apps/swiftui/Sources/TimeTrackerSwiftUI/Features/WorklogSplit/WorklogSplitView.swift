import SwiftUI
import TrackerClient

struct WorklogSplitSheet: View {
    @Environment(WorklogSplitStore.self) private var split

    var body: some View {
        DialogSheet(
            title: "Split worklog", message: split.taskName, systemImage: "scissors",
            tint: .task(id: split.original?.taskId), width: DialogSize.wideWidth, error: split.error,
            errorIdentifier: "worklog-split.error", isBusy: split.isSubmitting
        ) {
            DialogSection {
                if let original = split.original, let start = parseTimestamp(original.start) {
                    WorklogSplitOriginal(start: start, end: parseTimestamp(original.end))
                }
                LabeledContent {
                    DatePicker(
                        "Split at",
                        selection: Binding(get: { split.splitAt }, set: { split.setSplitAt($0) }),
                        displayedComponents: [.date, .hourAndMinute]
                    )
                    .labelsHidden()
                    .accessibilityIdentifier("worklog-split.time")
                } label: {
                    // The date picker speaks its own label, so VoiceOver reads this one only once.
                    Text("Split at").accessibilityHidden(true)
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
            Button("Split") { split.submit() }
                .accessibilityIdentifier("worklog-split.confirm")
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .disabled(!split.canSubmit)
        }
        .environment(\.timeZone, split.timezone)
    }
}

/// The worklog being split, as its day and time range. The sheet has no span bar, because the halves and the
/// destination list already fill the sheet's height.
private struct WorklogSplitOriginal: View {
    let start: Date
    /// `nil` while the worklog runs.
    let end: Date?
    @Environment(\.timeZone) private var timeZone

    var body: some View {
        var calendar = Calendar.autoupdatingCurrent
        calendar.timeZone = timeZone
        let span = WorklogSpan(start: start, end: end, now: .now, calendar: calendar)
        return LabeledContent(span.day) {
            Text(span.range)
                .monospacedDigit()
                .foregroundStyle(.secondary)
        }
    }
}

/// One half of the preview: its times, the task it belongs to and its duration. VoiceOver reads them as one line.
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
        HStack(alignment: .firstTextBaseline, spacing: Spacing.medium) {
            VStack(alignment: .leading, spacing: Spacing.xxSmall) {
                Text("\(half.title) · \(range)")
                    .monospacedDigit()
                Text(taskName)
                    .font(TextRole.detail)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .help(taskName)
            }
            Spacer()
            DurationLabel(duration: preview.duration)
                .font(TextRole.duration(.body))
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(half.title), \(range), \(taskName), \(spokenDuration(preview.seconds))")
        .accessibilityIdentifier("worklog-split.preview.\(half.rawValue)")
    }
}

/// The optional move of one half: the switch, the half to move and the destination search.
private struct WorklogSplitMoveSection: View {
    @Environment(WorklogSplitStore.self) private var split

    var body: some View {
        DialogSection {
            LabeledContent("Move one half to another task") {
                Toggle(
                    "Move one half to another task",
                    isOn: Binding(get: { split.movesHalf }, set: { split.setMovesHalf($0) })
                )
                .labelsHidden()
                .toggleStyle(.switch)
                .accessibilityIdentifier("worklog-split.move")
            }
            if split.movesHalf {
                LabeledContent("Half to move") {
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
                resultsHeight: 110, moveSelection: { split.moveSelection(by: $0) }, submit: { split.submit() },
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
