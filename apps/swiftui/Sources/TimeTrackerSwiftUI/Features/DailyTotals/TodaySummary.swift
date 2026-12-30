import SwiftUI
import TrackerClient

/// The top of the sidebar and the day overview's destination: today's total across all tasks, one bar that splits it
/// by task, and a readout that names the hovered or selected task and its share. Once there is a project, the bar groups
/// the tasks by project, and the projects with the most time take the readout's place until a segment is hovered.
/// Clicking the summary, or pressing Space or Return while it has focus, shows the day overview but leaves the keyboard
/// in the sidebar. ⌘0 also gives it to the overview. Clicking a segment, or pressing Space or Return on it, shows its
/// task, on the other tab if needed.
struct TodaySummary: View {
    @Environment(DailyTotalsStore.self) private var dailyTotals
    @Environment(NavigationStore.self) private var navigation
    @Environment(ProjectStore.self) private var projects
    @State private var hovered: String?
    @State private var isHovered = false

    var body: some View {
        let groups = dailyTotals.shareGroups
        let shares = dailyTotals.shares
        let selected = navigation.shownTaskID
        let isSelected = navigation.showsDayOverview
        // The bar and the readout keep their place without shares, so the list doesn't move when the first time
        // arrives.
        VStack(alignment: .leading, spacing: Spacing.small) {
            heading
            DailyTotalsBar(groups: groups, selected: selected, hovered: $hovered)
            let hoveredShare = shares.first { $0.id == hovered }
            if projects.projects.isEmpty {
                readout(hoveredShare ?? shares.first { $0.id == selected })
            } else {
                TodayProjectsRow(groups: groups)
                    .opacity(hoveredShare == nil ? 1 : 0)
                    .overlay { readout(hoveredShare) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(Spacing.small)
        .background {
            RoundedRectangle(cornerRadius: CornerRadius.medium, style: .continuous)
                .fill(.quinary)
                .opacity(isSelected ? Emphasis.full : isHovered ? Emphasis.hoveredRow : 0)
        }
        .contentShape(RoundedRectangle(cornerRadius: CornerRadius.medium, style: .continuous))
        .contentShape(.focusEffect, RoundedRectangle(cornerRadius: CornerRadius.medium, style: .continuous))
        .onHover { isHovered = $0 }
        .onTapGesture { navigation.showDayOverview() }
        // Not a Button, because a button's label would hide the segments' own buttons from VoiceOver. Keyboard
        // navigation still reaches it like a button, and Space or Return shows the day overview.
        .focusable(interactions: .activate)
        .onKeyPress(keys: [.space, .return]) { _ in
            navigation.showDayOverview()
            return .handled
        }
        .animation(Motion.standard, value: isSelected)
        .help(dailyTotals.totalsExplanation)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
        .accessibilityHint("Shows the day overview")
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { navigation.showDayOverview() }
        .accessibilityIdentifier("today-summary")
    }

    /// The heading's text, which VoiceOver reads as the summary's name.
    private var title: String { dailyTotals.status == .cached ? "Today, cached" : "Today" }

    private var heading: some View {
        HStack(alignment: .firstTextBaseline, spacing: Spacing.small) {
            Image(systemName: "calendar.day.timeline.left")
                .font(TextRole.heading)
                .foregroundStyle(Color.accentColor)
                .accessibilityHidden(true)
            Text(title)
                .font(TextRole.heading)
                .foregroundStyle(.secondary)
            total
                .accessibilityIdentifier("today-summary.total")
            Spacer(minLength: Spacing.xSmall)
            Text("⌘0")
                .font(TextRole.duration(.caption))
                .foregroundStyle(.tertiary)
                .accessibilityHidden(true)
        }
    }

    @ViewBuilder private var total: some View {
        if let seconds = dailyTotals.dayTotal.map(Int.init), seconds > 0 {
            DurationLabel(duration: DurationText(seconds: seconds))
                .font(TextRole.dayTotal)
                .foregroundStyle(.primary)
                .lineLimit(1)
                .accessibilityLabel(spokenDuration(seconds))
        } else {
            Text(placeholder)
                .font(TextRole.detail)
                .foregroundStyle(.tertiary)
        }
    }

    private var placeholder: String {
        if dailyTotals.dayTotal != nil { return "Nothing tracked yet" }
        return dailyTotals.status == .loading ? "Loading" : "Unavailable"
    }

    /// The readout keeps its line while no share is focused, so the list below doesn't move. VoiceOver reads the same
    /// facts from the segments.
    private func readout(_ share: DailyTotalShare?) -> some View {
        HStack(spacing: Spacing.xSmall) {
            Circle()
                .fill(share.map { ColorRole.task(TaskColor.forTaskID($0.taskID)) } ?? .clear)
                .frame(width: IconSize.marker, height: IconSize.marker)
            Text(share?.name ?? " ")
                .lineLimit(1)
                .truncationMode(.tail)
                .layoutPriority(1)
            if let projectName = projects.name(projectID: share?.projectID) {
                Text(projectName)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            Spacer(minLength: Spacing.xSmall)
            Text(share.map { "\($0.percent)%" } ?? "")
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .fixedSize()
        }
        .font(TextRole.caption)
        .opacity(share == nil ? 0 : 1)
        .accessibilityHidden(true)
    }
}

/// One segment per task with time today, as wide as the task's share, or an empty track without shares. Projects have a
/// wider gap between them. Every segment keeps its full color, unless the sidebar's filter hides its project; the
/// selected one is taller.
private struct DailyTotalsBar: View {
    let groups: [DailyTotalShareGroup]
    let selected: String?
    @Binding var hovered: String?
    @Environment(NavigationStore.self) private var navigation
    @Environment(TaskGroupStore.self) private var taskGroups
    @Environment(ProjectStore.self) private var projects

    private static let height: CGFloat = 8
    /// The selected task's segment. The bar keeps this height, so selecting a task doesn't move the list.
    private static let selectedHeight: CGFloat = 12
    /// The narrowest segment, so a task with a few seconds stays visible and clickable.
    private static let minimumSegment: CGFloat = 4

    var body: some View {
        GeometryReader { proxy in
            if groups.isEmpty {
                RoundedRectangle(cornerRadius: CornerRadius.small, style: .continuous)
                    .fill(.quaternary)
                    .frame(height: Self.height)
                    .frame(maxHeight: .infinity)
            } else {
                let layout = DailyTotalsBarLayout(
                    groups: groups.map { $0.shares.map(\.fraction) }, width: proxy.size.width, gap: Spacing.xxSmall,
                    groupGap: Spacing.small, minimum: Self.minimumSegment)
                HStack(spacing: layout.groupGap) {
                    ForEach(Array(zip(groups, layout.widths)), id: \.0.projectID) { group, widths in
                        HStack(spacing: layout.gap) {
                            ForEach(Array(zip(group.shares, widths)), id: \.0.id) { share, width in
                                segment(share, width: width)
                            }
                        }
                        .opacity(isShown(group) ? Emphasis.full : Emphasis.disabled)
                    }
                }
                .animation(Motion.standard, value: taskGroups.filter)
            }
        }
        .frame(height: Self.selectedHeight)
    }

    private func isShown(_ group: DailyTotalShareGroup) -> Bool {
        taskGroups.filter.map { $0.projectID == group.projectID } ?? true
    }

    private func segment(_ share: DailyTotalShare, width: CGFloat) -> some View {
        let color = ColorRole.task(TaskColor.forTaskID(share.taskID))
        let isSelected = share.id == selected
        return Button {
            navigation.showTask(id: share.taskID)
        } label: {
            RoundedRectangle(cornerRadius: CornerRadius.small, style: .continuous)
                .fill(color)
                .frame(width: width, height: isSelected ? Self.selectedHeight : Self.height)
                .frame(height: Self.selectedHeight)
                .contentShape(Rectangle())
                .animation(Motion.standard, value: isSelected)
        }
        .buttonStyle(.plain)
        // A focused button takes Space but not Return, which would reach the summary and show the day overview.
        .onKeyPress(.return) {
            navigation.showTask(id: share.taskID)
            return .handled
        }
        .onHover { inside in
            if inside {
                hovered = share.id
            } else if hovered == share.id {
                hovered = nil
            }
        }
        .help("\(share.name), \(share.percent)%")
        .accessibilityLabel(share.accessibilityLabel(projectName: projects.name(projectID: share.projectID)))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier("today-summary.share.\(share.taskID)")
    }
}
