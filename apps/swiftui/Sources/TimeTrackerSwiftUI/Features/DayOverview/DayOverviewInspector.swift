import SwiftUI
import TrackerClient

/// What the user can do with the selected worklog. Each action opens the dialog that the task history opens too.
enum DayOverviewWorklogAction: CaseIterable {
    case editTimes
    case split
    case move
    case delete

    var title: String {
        switch self {
        case .editTimes: "Edit times..."
        case .split: "Split..."
        case .move: "Move to task..."
        case .delete: "Delete..."
        }
    }

    var systemImage: String {
        switch self {
        case .editTimes: "clock.arrow.2.circlepath"
        case .split: "scissors"
        case .move: "arrow.turn.up.right"
        case .delete: "trash"
        }
    }

    var identifier: String {
        switch self {
        case .editTimes: "edit-times"
        case .split: "split"
        case .move: "move"
        case .delete: "delete"
        }
    }
}

/// The four actions of one worklog as buttons, with a divider before Delete. The inspector, the compact inspector
/// and a block's context menu draw them with their own labels. The dialogs get the whole worklog with its uncut times,
/// which their writes expect.
struct DayOverviewWorklogActions<ActionLabel: View>: View {
    let worklog: WorklogItem
    let identifierPrefix: String
    @ViewBuilder let label: (DayOverviewWorklogAction) -> ActionLabel
    @Environment(WorklogCorrectionStore.self) private var correction
    @Environment(WorklogSplitStore.self) private var split
    @Environment(WorklogMoveStore.self) private var move
    @Environment(WorklogDeletionStore.self) private var deletion

    var body: some View {
        button(.editTimes)
        button(.split)
        button(.move)
        Divider()
        button(.delete)
    }

    private func button(_ action: DayOverviewWorklogAction) -> some View {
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

    private func canPerform(_ action: DayOverviewWorklogAction) -> Bool {
        switch action {
        case .editTimes: correction.canOpen
        case .split: split.canOpen
        case .move: move.canOpen
        // Running worklogs cannot be deleted. Stop the timer first.
        case .delete: deletion.canOpen && worklog.end != nil
        }
    }

    private func perform(_ action: DayOverviewWorklogAction) {
        switch action {
        case .editTimes: correction.open(worklog: worklog)
        case .split: split.open(worklog: worklog)
        case .move: move.open(worklog: worklog)
        case .delete: deletion.open(worklog: worklog)
        }
    }
}

/// The selected worklog in place of the totals column: its task, duration and times, and its actions. Escape or the
/// close button returns to the totals, and the arrow keys select the previous or next worklog.
struct WorklogInspector: View {
    let segment: DayOverviewSegment
    let day: DayOverviewDay
    @Environment(DayOverviewStore.self) private var store

    var body: some View {
        let format = DayOverviewFormat(store: store)
        VStack(alignment: .leading, spacing: Spacing.large) {
            HStack {
                Text("Worklog")
                    .font(TextRole.heading)
                    .foregroundStyle(.secondary)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                CloseInspectorButton()
            }
            VStack(alignment: .leading, spacing: Spacing.small) {
                InspectorTaskName(segment: segment)
                    .font(TextRole.detailEmphasis)
                WorklogDuration(segment: segment)
                    .font(TextRole.dayTotal)
                Text(format.worklogRange(of: segment, on: day))
                    .font(TextRole.duration(.title3))
                    .foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(SpokenWorklog(segment: segment, day: day, format: format).text)
            .accessibilityIdentifier("day-overview.inspector.summary")
            VStack(alignment: .leading, spacing: Spacing.xxSmall) {
                DayOverviewWorklogActions(worklog: segment.worklog, identifierPrefix: "day-overview.inspector") {
                    InspectorActionLabel(action: $0)
                }
                .buttonStyle(InspectorActionStyle())
            }
            Spacer(minLength: 0)
            Text("↑ ↓ previous or next worklog · Esc closes")
                .font(TextRole.caption)
                .foregroundStyle(.tertiary)
                .accessibilityHidden(true)
        }
        .padding(Spacing.large)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Worklog")
        .accessibilityIdentifier("day-overview.inspector")
    }
}

/// The selected worklog in a narrow detail: one line under the day strip in place of the task totals, with the actions
/// as icons.
struct CompactWorklogInspector: View {
    let segment: DayOverviewSegment
    let day: DayOverviewDay
    @Environment(DayOverviewStore.self) private var store

    var body: some View {
        let format = DayOverviewFormat(store: store)
        HStack(spacing: Spacing.small) {
            HStack(spacing: Spacing.small) {
                InspectorTaskName(segment: segment)
                Text(format.worklogRange(of: segment, on: day))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .layoutPriority(1)
                WorklogDuration(segment: segment)
                    .fontWeight(.semibold)
                    .fixedSize()
            }
            .font(TextRole.caption)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(SpokenWorklog(segment: segment, day: day, format: format).text)
            .accessibilityIdentifier("day-overview.inspector.summary")
            Spacer(minLength: Spacing.xSmall)
            HStack(spacing: Spacing.xxSmall) {
                DayOverviewWorklogActions(worklog: segment.worklog, identifierPrefix: "day-overview.inspector") {
                    Image(systemName: $0.systemImage)
                }
                .buttonStyle(.icon(.compact))
                .fixedSize()
                CloseInspectorButton()
            }
            .font(TextRole.statusGlyph)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Worklog")
        .accessibilityIdentifier("day-overview.inspector")
    }
}

/// The task's color, its name and whether it is archived.
private struct InspectorTaskName: View {
    let segment: DayOverviewSegment

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Spacing.small) {
            Circle()
                .fill(ColorRole.task(TaskColor.forTaskID(segment.taskId)))
                .frame(width: IconSize.marker, height: IconSize.marker)
            Text(segment.taskName)
                .lineLimit(2)
                .truncationMode(.tail)
            if segment.taskArchived {
                Text("archived")
                    .font(TextRole.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize()
            }
        }
    }
}

/// The whole worklog's duration. Only the running worklog reads the clock and ticks.
private struct WorklogDuration: View {
    let segment: DayOverviewSegment
    @Environment(TrackingStore.self) private var tracking

    var body: some View {
        DurationLabel(duration: DurationText(seconds: WorklogSeconds(segment: segment, tracking: tracking).value))
            .monospacedDigit()
    }
}

/// The whole worklog's seconds, read from the clock only while the worklog runs.
private struct WorklogSeconds {
    let value: Int

    init(segment: DayOverviewSegment, tracking: TrackingStore) {
        let durations =
            segment.worklogEnd == nil
            ? DayOverviewDurations(tracking: tracking)
            : DayOverviewDurations.atLastRead
        value = durations.worklogSeconds(of: segment)
    }
}

/// The inspector's summary for VoiceOver. A running worklog reads its seconds at the last read, so VoiceOver doesn't
/// announce a new label every second.
private struct SpokenWorklog {
    let text: String

    init(segment: DayOverviewSegment, day: DayOverviewDay, format: DayOverviewFormat) {
        let seconds = DayOverviewDurations.atLastRead.worklogSeconds(of: segment)
        text = format.spokenWorklog(segment, on: day, seconds: seconds)
    }
}

private struct CloseInspectorButton: View {
    @Environment(DayOverviewStore.self) private var store

    var body: some View {
        Button {
            store.selectWorklog(nil)
        } label: {
            Image(systemName: "xmark")
                .font(TextRole.statusGlyph)
        }
        .buttonStyle(.icon(.compact))
        .help("Close (Esc)")
        .accessibilityLabel("Close worklog")
        .accessibilityIdentifier("day-overview.inspector.close")
    }
}

private struct InspectorActionLabel: View {
    let action: DayOverviewWorklogAction

    var body: some View {
        HStack(spacing: Spacing.small) {
            Image(systemName: action.systemImage)
                .frame(width: IconSize.regular)
            Text(action.title)
            Spacer(minLength: 0)
        }
    }
}

/// An inspector action as a full-width row that tints on hover, with the destructive one in the error color.
private struct InspectorActionStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        InspectorActionBody(configuration: configuration)
    }
}

private struct InspectorActionBody: View {
    let configuration: ButtonStyleConfiguration
    @Environment(\.isEnabled) private var isEnabled
    @State private var isHovered = false

    var body: some View {
        let tint =
            isEnabled && configuration.isPressed
            ? Emphasis.pressedTint : isEnabled && isHovered ? Emphasis.hoverTint : 0
        configuration.label
            .font(TextRole.body)
            .foregroundStyle(configuration.role == .destructive ? ColorRole.error : Color.primary)
            .padding(.horizontal, Spacing.small)
            .padding(.vertical, Spacing.small - Spacing.xxSmall)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                RoundedRectangle(cornerRadius: CornerRadius.small, style: .continuous)
                    .fill(.primary.opacity(tint))
            }
            .contentShape(RoundedRectangle(cornerRadius: CornerRadius.small, style: .continuous))
            .opacity(isEnabled ? Emphasis.full : Emphasis.disabled)
            .animation(Motion.quick, value: tint)
            .onHover { isHovered = $0 }
            .onChange(of: isEnabled) { if !isEnabled { isHovered = false } }
    }
}
