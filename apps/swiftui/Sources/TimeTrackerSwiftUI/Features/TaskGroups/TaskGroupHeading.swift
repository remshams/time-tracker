import SwiftUI
import TrackerClient

/// The heading of a project's tasks in the sidebar: its name and today's total. A click on it or on its chevron hides or
/// shows the tasks, unless the sidebar shows only this project. While they are hidden, it shows their number and a mark
/// for a running task. The plus button and, while the tasks show, the chevron appear under the pointer.
///
/// macOS merges a list's section header into one accessibility element, so the title speaks for the whole heading and the
/// other parts are hidden.
struct TaskGroupHeading: View {
    let group: TaskGroup
    /// Whether dragged tasks would move to this project when dropped now.
    let isDropTarget: Bool
    @Environment(TaskGroupStore.self) private var taskGroups
    @Environment(TaskCreationStore.self) private var creation
    @Environment(TrackingStore.self) private var tracking
    @Environment(ConnectionStore.self) private var connection
    @Environment(PresentationGate.self) private var gate
    @Environment(\.iconButtonsShowHover) private var showsHover
    @State private var isHovered = false

    private var hovered: Bool { isHovered || showsHover }
    private var runningTask: TaskItem? {
        connection.stale ? nil : group.hiddenRunningTask(activeTaskID: tracking.active?.taskId)
    }

    var body: some View {
        HStack(spacing: Spacing.small) {
            TaskGroupTitle(group: group, runningTask: runningTask, toggle: toggle, newTask: newTask)
            if hovered && group.offersNewTask { plus }
            if group.isCollapsed {
                Text(group.countText)
                    .font(TextRole.caption)
                    .foregroundStyle(.tertiary)
                    .fixedSize()
                    .accessibilityHidden(true)
            }
            if let runningTask {
                TaskIndicatorView(taskID: runningTask.id, isRunning: true, hasTimeToday: true)
                    .help("Tracking \(runningTask.name)")
                    .accessibilityHidden(true)
            }
            Spacer(minLength: 0)
            HStack(spacing: 0) {
                TaskGroupTotal(projectID: group.project?.id)
                chevron
            }
        }
        // The header's own inset ends further out than the rows below it.
        .padding(.trailing, Spacing.medium + Spacing.xxSmall)
        .frame(height: IconSize.largeButton)
        .background {
            if isDropTarget {
                RoundedRectangle(cornerRadius: CornerRadius.medium)
                    .fill(Color.accentColor.opacity(Emphasis.pressedTint))
                    // As wide as the selection of a row.
                    .padding(.leading, -Spacing.xSmall)
                    .padding(.trailing, Spacing.small)
            }
        }
        .contentShape(Rectangle())
        // Otherwise ⌘A selects the headings too.
        .selectionDisabled()
        .onHover { isHovered = $0 }
        .onTapGesture(perform: toggle)
        .contextMenu {
            if group.offersNewTask {
                Button("New task in \(group.title)", action: newTask)
                    .disabled(!gate.canPresent)
                Divider()
            }
            if taskGroups.filter == nil {
                Button("Expand all") { withAnimation(Motion.standard) { taskGroups.expandAll() } }
                Button("Collapse all") { withAnimation(Motion.standard) { taskGroups.collapseAll() } }
            } else {
                Button("Show all projects") { withAnimation(Motion.standard) { taskGroups.show(only: nil) } }
            }
        }
    }

    private var plus: some View {
        Button(action: newTask) {
            Image(systemName: "plus")
        }
        .buttonStyle(.icon(.compact))
        .disabled(!gate.canPresent)
        .help("New task in \(group.title)")
        .accessibilityHidden(true)
    }

    /// Takes the place of the seconds in the rows below, so hours and minutes line up. VoiceOver uses the title's
    /// action instead.
    private var chevron: some View {
        Text(":00")
            .font(TextRole.duration())
            .hidden()
            .overlay(alignment: .trailing) {
                if group.canCollapse && (group.isCollapsed || hovered) {
                    Image(systemName: "chevron.right")
                        .font(TextRole.captionEmphasis)
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(group.isCollapsed ? 0 : 90))
                }
            }
            .accessibilityHidden(true)
    }

    private func toggle() { withAnimation(Motion.standard) { taskGroups.toggle(group) } }

    private func newTask() { creation.open(projectID: group.project?.id) }
}

/// The project's name. VoiceOver reads the whole heading from it, and with keyboard navigation it takes focus, where
/// Space or Return hides or shows the tasks.
private struct TaskGroupTitle: View {
    let group: TaskGroup
    let runningTask: TaskItem?
    let toggle: () -> Void
    let newTask: () -> Void
    @Environment(DailyTotalsStore.self) private var dailyTotals

    var body: some View {
        Text(group.title)
            .font(TextRole.groupHeading)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .truncationMode(.tail)
            .focusable(group.canCollapse, interactions: .activate)
            .onKeyPress(keys: [.space, .return]) { _ in
                toggle()
                return .handled
            }
            .help(group.title)
            .accessibilityValue(
                group.accessibilityValue(
                    seconds: dailyTotals.projectSeconds(projectID: group.project?.id), runningTask: runningTask)
            )
            .accessibilityAddTraits(.isHeader)
            .accessibilityAction { toggle() }
            .accessibilityActions {
                if group.offersNewTask { Button("New task in \(group.title)", action: newTask) }
            }
            .accessibilityIdentifier("task-sidebar.group.\(group.id)")
    }
}

/// Today's total in hours and minutes. It reads the total here, so a tick doesn't redraw the heading.
private struct TaskGroupTotal: View {
    let projectID: String?
    @Environment(DailyTotalsStore.self) private var dailyTotals

    var body: some View {
        if let seconds = dailyTotals.projectSeconds(projectID: projectID) {
            Text(DurationText(seconds: seconds).hoursAndMinutes)
                .font(TextRole.duration())
                .foregroundStyle(.secondary)
                .fixedSize()
                .help(dailyTotals.totalsExplanation)
                .accessibilityHidden(true)
        }
    }
}
