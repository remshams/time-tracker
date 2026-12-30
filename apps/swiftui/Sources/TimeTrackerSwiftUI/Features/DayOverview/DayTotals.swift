import SwiftUI
import TrackerClient

/// The column next to the timeline: each task's time on the day, most time first, below its project once there is one,
/// and when the day started and ended and how much of it went untracked. The day's total sits in the strip's chip above,
/// so the column doesn't repeat it.
struct DayTotalsColumn: View {
    let day: DayOverviewDay
    @Environment(DayOverviewStore.self) private var store
    @Environment(ProjectStore.self) private var projects

    var body: some View {
        let format = DayOverviewFormat(store: store)
        let hasProjects = !projects.projects.isEmpty
        ScrollView {
            VStack(alignment: .leading, spacing: Spacing.large) {
                Text(hasProjects ? "By project" : "By task")
                    .font(TextRole.heading)
                    .foregroundStyle(.secondary)
                    .accessibilityAddTraits(.isHeader)
                if hasProjects {
                    ForEach(day.projectTotals) { ProjectTotalSection(total: $0, day: day) }
                } else {
                    VStack(alignment: .leading, spacing: Spacing.medium) {
                        ForEach(day.taskTotals) { total in
                            TaskTotalRow(total: total, day: day)
                        }
                    }
                }
                Divider()
                Grid(alignment: .leading, horizontalSpacing: Spacing.medium, verticalSpacing: Spacing.small) {
                    fact("Started", Text(format.firstStart(of: day)), identifier: "first-start")
                    fact("Ended", Text(format.lastEnd(of: day)), identifier: "last-end")
                    GridRow {
                        Text("Tracked").foregroundStyle(.secondary)
                        TrackedTime(day: day)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("day-overview.fact.tracked")
                    fact(
                        "Untracked", DurationLabel.text(DurationText(seconds: day.untrackedSeconds)),
                        identifier: "untracked")
                }
                .font(TextRole.detail)
            }
            .padding(Spacing.large)
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("day-overview.totals")
    }

    private func fact(_ label: String, _ value: Text, identifier: String) -> some View {
        GridRow {
            Text(label).foregroundStyle(.secondary)
            value.monospacedDigit()
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("day-overview.fact.\(identifier)")
    }
}

/// The day's tracked time. Only a day with a running worklog reads the clock and ticks.
private struct TrackedTime: View {
    let day: DayOverviewDay
    @Environment(TrackingStore.self) private var tracking

    var body: some View {
        let seconds = DayOverviewDurations(tracking: tracking, ticking: day.segments.contains(where: \.running))
            .trackedSeconds(of: day)
        DurationLabel(duration: DurationText(seconds: seconds))
            .monospacedDigit()
            .accessibilityLabel(spokenDuration(seconds))
    }
}

/// One task's time on the day, with a bar for its share of the day's total.
private struct TaskTotalRow: View {
    let total: DayOverviewTaskTotal
    let day: DayOverviewDay
    @Environment(TrackingStore.self) private var tracking

    var body: some View {
        let color = ColorRole.task(TaskColor.forTaskID(total.taskId))
        let isRunning = day.isRunning(total)
        let seconds = DayOverviewDurations(tracking: tracking, ticking: isRunning).seconds(of: total, on: day)
        VStack(alignment: .leading, spacing: Spacing.xSmall) {
            HStack(alignment: .firstTextBaseline, spacing: Spacing.small) {
                TaskTotalIndicator(total: total, isRunning: isRunning)
                VStack(alignment: .leading, spacing: Spacing.xxSmall) {
                    Text(total.taskName)
                        .font(TextRole.detailEmphasis)
                        .lineLimit(2)
                    if total.taskArchived { ArchivedTag() }
                }
                Spacer(minLength: Spacing.xSmall)
                DurationLabel(duration: DurationText(seconds: seconds))
                    .font(TextRole.duration(.callout))
                    .fontWeight(isRunning ? .semibold : .regular)
                    .foregroundStyle(isRunning ? color : Color.primary)
                    .fixedSize()
            }
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Capsule().fill(.quinary)
                    Capsule().fill(color)
                        .frame(
                            width: max(
                                DayOverviewMetrics.shareBar,
                                proxy.size.width * Double(total.seconds) / Double(max(1, day.totalSeconds))))
                }
            }
            .frame(height: DayOverviewMetrics.shareBar)
            .padding(.leading, IconSize.regular + Spacing.small)
            .accessibilityHidden(true)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spokenTotal(total, seconds: seconds))
        .accessibilityIdentifier("day-overview.task-total.\(total.taskId)")
    }
}

/// The totals in a narrow detail: one entry per task, or per project once there is one, on a line under the day strip.
/// Names shorten to fit the line but stay readable, and when the entries still don't fit, the line scrolls sideways.
struct CompactTotals: View {
    let day: DayOverviewDay
    @Environment(ProjectStore.self) private var projects
    @State private var visibleWidth: CGFloat = 0

    var body: some View {
        ScrollView(.horizontal) {
            AtLeastVisibleWidth(width: visibleWidth) {
                HStack(spacing: Spacing.medium) {
                    if projects.projects.isEmpty {
                        ForEach(day.taskTotals) { CompactTaskTotal(total: $0, day: day) }
                    } else {
                        ForEach(day.projectTotals) { CompactProjectTotal(total: $0, day: day) }
                    }
                }
            }
        }
        .onGeometryChange(for: CGFloat.self) {
            $0.size.width
        } action: {
            visibleWidth = $0
        }
        .accessibilityIdentifier("day-overview.compact-totals")
    }
}

/// One task in the narrow totals.
private struct CompactTaskTotal: View {
    let total: DayOverviewTaskTotal
    let day: DayOverviewDay
    @Environment(DayOverviewStore.self) private var store
    @Environment(TrackingStore.self) private var tracking

    var body: some View {
        let format = DayOverviewFormat(store: store)
        let color = ColorRole.task(TaskColor.forTaskID(total.taskId))
        let isRunning = day.isRunning(total)
        let seconds = DayOverviewDurations(tracking: tracking, ticking: isRunning).seconds(of: total, on: day)
        HStack(spacing: Spacing.xSmall) {
            Circle().fill(color).frame(width: IconSize.marker, height: IconSize.marker)
            // The line has no room for the archived tag, so the tooltip says it.
            ShortenedToFit(readableWidth: DayOverviewMetrics.compactName) {
                Text(total.taskName).lineLimit(1).truncationMode(.tail)
            }
            Text(DurationText(seconds: seconds).hoursAndMinutes)
                .monospacedDigit()
                .fontWeight(.semibold)
                .foregroundStyle(isRunning ? color : Color.primary)
                .fixedSize()
        }
        .font(TextRole.caption)
        .help("\(tooltipName(total.taskName, archived: total.taskArchived)), \(format.shortDuration(seconds))")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spokenTotal(total, seconds: seconds))
        .accessibilityIdentifier("day-overview.task-total.\(total.taskId)")
    }
}

/// The mark before a task's name in the column. Its center sits a little below the name's baseline, as the dot of a list
/// item would.
struct TaskTotalIndicator: View {
    let total: DayOverviewTaskTotal
    let isRunning: Bool

    var body: some View {
        let drop = Spacing.xSmall
        TaskIndicatorView(taskID: total.taskId, isRunning: isRunning, hasTimeToday: true)
            .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + drop }
    }
}

/// A task's name in a tooltip, which says that the task is archived.
func tooltipName(_ name: String, archived: Bool) -> String { archived ? "\(name) (archived)" : name }

/// What VoiceOver reads for a task's time on the day, in the column and in the narrow totals.
func spokenTotal(_ total: DayOverviewTaskTotal, seconds: Int) -> String {
    "\(total.taskName)\(total.taskArchived ? ", archived task" : ""), \(spokenDuration(seconds))"
}

/// Offers its content the visible width, so the content can shorten to fit it, and grows past that width when the
/// content can't, so that a scroll view around it reaches the rest.
private struct AtLeastVisibleWidth: Layout {
    let width: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let content = subviews.first else { return .zero }
        let size = content.sizeThatFits(ProposedViewSize(width: width, height: proposal.height))
        return CGSize(width: max(width, size.width), height: size.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        // With the wider `bounds`, the content would share out the space again and could end past the scroll view's end.
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(width: width, height: bounds.height))
    }
}
