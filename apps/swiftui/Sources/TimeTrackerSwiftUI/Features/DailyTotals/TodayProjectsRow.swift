import SwiftUI
import TrackerClient

/// The projects with the most time today under the bar, the number of the others, and a menu with every project. A click
/// on a name shows only that project in the sidebar, and a click on the shown one shows all again.
struct TodayProjectsRow: View {
    let groups: [DailyTotalShareGroup]
    @Environment(ProjectStore.self) private var projects
    @Environment(TaskGroupStore.self) private var taskGroups

    /// As high as a filtered project's capsule, so turning the filter on doesn't move the list.
    private static let height: CGFloat = 17

    var body: some View {
        HStack(spacing: Spacing.small) {
            // Long names shorten first. When they would become unreadable, fewer projects show.
            ViewThatFits(in: .horizontal) {
                names(limit: 3)
                names(limit: 2)
                names(limit: 1)
            }
            Spacer(minLength: 0).layoutPriority(-1)
            ProjectFilterMenu()
        }
        .frame(height: Self.height)
    }

    private func names(limit: Int) -> some View {
        let today = TodayProjects(
            groups: groups, projects: projects.projects, filter: taskGroups.filter, limit: limit)
        return HStack(spacing: Spacing.medium) {
            ForEach(today.entries) { entry in
                TodayProjectButton(entry: entry, height: Self.height)
                    .opacity(taskGroups.filter == nil || entry.isFiltered ? Emphasis.full : Emphasis.disabled)
            }
            if today.others > 0 {
                Text("+\(today.others)")
                    .foregroundStyle(.secondary)
                    .fixedSize()
                    .opacity(taskGroups.filter == nil ? Emphasis.full : Emphasis.disabled)
                    .help("\(today.others) more with time today")
                    .accessibilityLabel("\(today.others) more with time today")
            }
        }
        .font(TextRole.caption)
    }
}

/// A project's name and time. While the sidebar shows only this project, it is a filled capsule with a cross.
private struct TodayProjectButton: View {
    let entry: TodayProjects.Entry
    let height: CGFloat
    @Environment(TaskGroupStore.self) private var taskGroups

    var body: some View {
        Button(action: toggle) {
            HStack(spacing: Spacing.xSmall) {
                ShortenedToFit(readableWidth: entry.isFiltered ? 96 : 72) {
                    Text(entry.name).lineLimit(1).truncationMode(.tail)
                }
                if let seconds = entry.seconds {
                    Text(DurationText(seconds: seconds).hoursAndMinutes)
                        .monospacedDigit()
                        .foregroundStyle(entry.isFiltered ? AnyShapeStyle(.foreground) : AnyShapeStyle(.secondary))
                        .fixedSize()
                }
                if entry.isFiltered { Image(systemName: "xmark").font(TextRole.actionGlyph) }
            }
            .foregroundStyle(entry.isFiltered ? Color(nsColor: .alternateSelectedControlTextColor) : Color.primary)
            .fontWeight(entry.isFiltered ? .medium : .regular)
            .padding(.horizontal, entry.isFiltered ? Spacing.small : 0)
            .frame(height: height)
            .background { if entry.isFiltered { Capsule().fill(Color.accentColor) } }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        // A focused button takes Space but not Return, which would reach the summary and show the day overview.
        .onKeyPress(.return) {
            toggle()
            return .handled
        }
        .help(entry.isFiltered ? "Show all projects" : "Show only \(entry.name)")
        .accessibilityLabel(entry.accessibilityLabel)
        .accessibilityHint(entry.isFiltered ? "Shows all projects" : "Shows only this project")
        .accessibilityAddTraits(entry.isFiltered ? .isSelected : [])
        .accessibilityIdentifier("today-summary.project.\(entry.id)")
    }

    private func toggle() {
        let filter = entry.isFiltered ? nil : ProjectFilter(projectID: entry.projectID)
        withAnimation(Motion.standard) { taskGroups.show(only: filter) }
    }
}

/// Every project with its time today, also those without any, to show only that one in the sidebar.
private struct ProjectFilterMenu: View {
    @Environment(ProjectStore.self) private var projects
    @Environment(TaskGroupStore.self) private var taskGroups
    @Environment(DailyTotalsStore.self) private var dailyTotals

    var body: some View {
        let isFiltered = taskGroups.filter != nil
        Menu {
            Toggle("All projects", isOn: Binding(get: { !isFiltered }, set: { _ in choose(nil) }))
            Divider()
            ForEach(projects.projects) { choice($0.name, projectID: $0.id) }
            Divider()
            choice("No project", projectID: nil)
        } label: {
            Image(systemName: isFiltered ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease")
                .foregroundStyle(isFiltered ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.foreground))
        }
        .menuStyle(.button)
        .buttonStyle(.icon(.compact))
        .menuIndicator(.hidden)
        .fixedSize()
        // Space opens the focused menu. Return doesn't, and would reach the summary and show the day overview.
        .onKeyPress(.return) { .handled }
        .help("Show one project's tasks")
        .accessibilityLabel("Show one project's tasks")
        .accessibilityIdentifier("today-summary.filter")
    }

    private func choice(_ name: String, projectID: String?) -> some View {
        let filter = ProjectFilter(projectID: projectID)
        let time = dailyTotals.projectSeconds(projectID: projectID).map { DurationText(seconds: $0).hoursAndMinutes }
        return Toggle(name, isOn: Binding(get: { taskGroups.filter == filter }, set: { _ in choose(filter) }))
            .badge(time.map { Text($0) })
    }

    private func choose(_ filter: ProjectFilter?) {
        withAnimation(Motion.standard) { taskGroups.show(only: filter) }
    }
}

/// Reports a text's full width up to `readableWidth`, so `ViewThatFits` accepts a long name that it can shorten, and
/// gives the text all the width there is.
private struct ShortenedToFit: Layout {
    let readableWidth: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let text = subviews.first else { return .zero }
        guard let width = proposal.width else {
            let full = text.sizeThatFits(.unspecified)
            return CGSize(width: min(full.width, readableWidth), height: full.height)
        }
        return text.sizeThatFits(ProposedViewSize(width: width, height: proposal.height))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}
