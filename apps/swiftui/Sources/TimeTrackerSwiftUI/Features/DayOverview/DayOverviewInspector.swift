import SwiftUI
import TrackerClient

/// The selected worklog in place of the totals column: its task and project, duration and times, and its actions.
/// Escape or the close button returns to the totals, and the arrow keys select the previous or next worklog.
struct WorklogInspector: View {
    let segment: DayOverviewSegment
    let day: DayOverviewDay
    @Environment(ProjectStore.self) private var projects
    @Environment(DayOverviewStore.self) private var store

    private var projectName: String? { projects.name(projectID: segment.projectId) }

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
                VStack(alignment: .leading, spacing: Spacing.xxSmall) {
                    InspectorTaskName(segment: segment, compact: false)
                        .font(TextRole.detailEmphasis)
                    if let projectName {
                        Text(projectName)
                            .font(TextRole.detail)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                            .help(projectName)
                            // Lines up with the task's name.
                            .padding(.leading, IconSize.marker + Spacing.small)
                    }
                }
                WorklogDuration(segment: segment)
                    .font(TextRole.dayTotal)
                Text(format.worklogRange(of: segment, on: day))
                    .font(TextRole.duration(.title3))
                    .foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(format.spokenWorklog(segment, on: day, projectName: projectName))
            .accessibilityIdentifier("day-overview.inspector.summary")
            VStack(alignment: .leading, spacing: Spacing.xxSmall) {
                WorklogActions(worklog: segment.worklog, identifierPrefix: "day-overview.inspector") {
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
/// as icons. A project adds a second line below the task's name.
struct CompactWorklogInspector: View {
    let segment: DayOverviewSegment
    let day: DayOverviewDay
    @Environment(ProjectStore.self) private var projects
    @Environment(DayOverviewStore.self) private var store

    private var projectName: String? { projects.name(projectID: segment.projectId) }

    var body: some View {
        let format = DayOverviewFormat(store: store)
        // The buttons have an empty edge of their own, so a small gap is enough and leaves the name more room.
        HStack(spacing: Spacing.xSmall) {
            HStack(spacing: Spacing.small) {
                VStack(alignment: .leading, spacing: 0) {
                    InspectorTaskName(segment: segment, compact: true)
                    if let projectName {
                        Text(projectName)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .help(projectName)
                            // Lines up with the task's name.
                            .padding(.leading, IconSize.marker + Spacing.xSmall)
                    }
                }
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
            .accessibilityLabel(format.spokenWorklog(segment, on: day, projectName: projectName))
            .accessibilityIdentifier("day-overview.inspector.summary")
            .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: Spacing.xxSmall) {
                WorklogActions(worklog: segment.worklog, identifierPrefix: "day-overview.inspector") {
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

/// The task's color, its name and whether it is archived. Only the wide column has room for a second line.
private struct InspectorTaskName: View {
    let segment: DayOverviewSegment
    let compact: Bool

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: compact ? Spacing.xSmall : Spacing.small) {
            Circle()
                .fill(ColorRole.task(TaskColor.forTaskID(segment.taskId)))
                .frame(width: IconSize.marker, height: IconSize.marker)
            Text(segment.taskName)
                .lineLimit(compact ? 1 : 2)
                .truncationMode(.tail)
            if segment.taskArchived { ArchivedTag() }
        }
    }
}

/// The whole worklog's duration. Only the running worklog reads the clock and ticks.
private struct WorklogDuration: View {
    let segment: DayOverviewSegment
    @Environment(TrackingStore.self) private var tracking
    @Environment(DayOverviewStore.self) private var store

    var body: some View {
        let seconds = DayOverviewDurations(tracking: tracking, ticking: segment.worklogEnd == nil)
            .worklogSeconds(of: segment, in: store.days)
        DurationLabel(duration: DurationText(seconds: seconds))
            .monospacedDigit()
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
    let action: WorklogAction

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
            .padding(.vertical, Spacing.xSmall)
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
