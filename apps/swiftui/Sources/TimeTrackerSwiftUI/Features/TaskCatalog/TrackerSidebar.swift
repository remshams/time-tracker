import SwiftUI
import TrackerClient

/// Today's summary, the Active and Archived switch, and one two-line row for each task in the tab, under a heading for
/// each project once there is one, or only for the filtered project. When the selected task or its project changes, or
/// its project expands, the list scrolls the task into view. ⌘-click, ⇧-click, ⇧ with the arrow keys and ⌘A select
/// several tasks. Dragging a selected task drags all of them, and a drop on a project's heading or on one of its tasks
/// moves them there.
struct TrackerSidebar: View {
    let availability: TrackingAvailability
    @Environment(TaskCatalogStore.self) private var catalog
    @Environment(TaskGroupStore.self) private var taskGroups
    @Environment(NavigationStore.self) private var navigation
    @Environment(TaskMoveStore.self) private var move
    @FocusState private var isListFocused: Bool
    /// The rows the list highlights. The navigation may take a change only in part, for example none when ⌘-click
    /// deselects the last row, and the list redraws only a value of its own that changes back.
    @State private var highlighted: Set<String> = []
    /// The heading or row under the dragged tasks. It holds the view and not its project, because a drag can enter the
    /// next row before it leaves the last one.
    @State private var dropTargetID: String?

    private var tabBinding: Binding<TaskTab> {
        Binding(get: { catalog.tab }, set: { catalog.changeTab($0) })
    }

    /// The task the list keeps in view, and the group that shows its row. A collapsed group shows none, so expanding it
    /// counts as a change.
    private func shownPosition(in groups: [TaskGroup]) -> [String?] {
        let taskID = navigation.shownTaskID
        return [taskID, groups.first { $0.visibleTasks.contains { $0.id == taskID } }?.id]
    }

    var body: some View {
        let groups = taskGroups.groups
        VStack(spacing: 0) {
            if !catalog.tasks.isEmpty {
                // The summary pads its own selection background, so its content lines up with the rows below.
                TodaySummary()
                    .padding(.horizontal, Spacing.small)
                    .padding(.bottom, Spacing.xSmall)
            }

            Picker("Tasks", selection: tabBinding) {
                ForEach(TaskTab.allCases) { tab in
                    Text(tab.rawValue).tag(tab)
                        .accessibilityIdentifier("task-sidebar.tab.\(tab.rawValue)")
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(.horizontal, Spacing.medium)
            .padding(.bottom, Spacing.xSmall)

            ScrollViewReader { proxy in
                List(selection: $highlighted) {
                    if groups.isEmpty {
                        ForEach(catalog.visibleTasks) { row($0) }
                    } else {
                        ForEach(groups) { group in
                            Section {
                                ForEach(group.visibleTasks) { task in
                                    dropDestination(row(task).draggable(task), id: task.id, in: group)
                                }
                            } header: {
                                let isTargeted =
                                    dropTargetID == group.id || group.visibleTasks.contains { $0.id == dropTargetID }
                                dropDestination(
                                    TaskGroupHeading(group: group, isDropTarget: isTargeted && move.canMove),
                                    id: group.id, in: group)
                            }
                        }
                    }
                }
                .listStyle(.sidebar)
                .onChange(of: highlighted) {
                    guard highlighted != navigation.selectedTaskIDs else { return }
                    navigation.select(highlighted)
                    highlighted = navigation.selectedTaskIDs
                }
                .onChange(of: navigation.selectedTaskIDs, initial: true) { highlighted = navigation.selectedTaskIDs }
                .focused($isListFocused)
                // The list takes focus when the window opens or reopens, unless ⌘0 opened it for the overview. Without
                // this, macOS focuses the first control of a reopened window, and with keyboard navigation on that
                // button shows a focus ring. macOS picks that control after `onAppear`, so the list takes focus after
                // the current update. It ignores `defaultFocus`.
                .onAppear {
                    // Without tasks, the request waits for the overview, which the empty state covers.
                    if navigation.dayOverviewAwaitsFocus, navigation.destination == .dayOverview { return }
                    Task { isListFocused = true }
                }
                .accessibilityIdentifier("task-sidebar.list")
                .contextMenu {
                    TaskContextMenu(task: nil)
                }
                .overlay {
                    if catalog.visibleTasks.isEmpty && groups.isEmpty {
                        TrackerSidebarEmptyList()
                    }
                }
                // Without an anchor, the list moves only as far as it must to show the whole row, so a fully visible
                // row stays put. The list may not show a new row yet, so the scroll runs after the current update.
                .onChange(of: shownPosition(in: groups)) {
                    guard let taskID = navigation.shownTaskID else { return }
                    Task { proxy.scrollTo(taskID) }
                }
            }
            Divider()
            ConnectionSummary()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func row(_ task: TaskItem) -> some View {
        TrackerSidebarRow(task: task, availability: availability)
            .id(task.id)
    }

    /// Lets tasks be dropped on a heading or row of `group`, unless its project is archived.
    @ViewBuilder
    private func dropDestination(_ view: some View, id: String, in group: TaskGroup) -> some View {
        if group.takesTasks {
            view.movesDroppedTasks(to: group.project?.id) { isTargeted in
                if isTargeted { dropTargetID = id } else if dropTargetID == id { dropTargetID = nil }
            }
        } else {
            view
        }
    }
}

/// Says that the tab has no tasks or, while no task list could be loaded, that the tracker can't be reached. It stays
/// empty while the first task list loads.
private struct TrackerSidebarEmptyList: View {
    @Environment(TaskCatalogStore.self) private var catalog
    @Environment(ConnectionStore.self) private var connection

    var body: some View {
        VStack(spacing: Spacing.small) {
            if catalog.loaded {
                Image(systemName: "tray")
                Text("No \(catalog.tab.rawValue.lowercased()) tasks")
                    .accessibilityIdentifier("task-sidebar.empty")
            } else if connection.isUnavailable {
                Image(systemName: "wifi.slash")
                Text(connection.statusText)
                    .accessibilityIdentifier("task-sidebar.unavailable")
            }
        }
        .foregroundStyle(.secondary)
    }
}

/// One task in the sidebar, always two lines tall: the color mark, the name, and when the task last ran or since when it
/// runs. Today's total sits at the trailing edge once the task has time today. Hovering a row whose task isn't the
/// tracking pill's and can start shows a start button in place of the total, so one task never shows two start or stop
/// controls. The button starts the task and stops the running one. Keyboard and VoiceOver users start a task from the
/// context menu or the row's accessibility action instead.
private struct TrackerSidebarRow: View {
    let task: TaskItem
    let availability: TrackingAvailability
    @Environment(TrackingStore.self) private var tracking
    @Environment(TrackingPill.self) private var pill
    @Environment(ConnectionStore.self) private var connection
    @Environment(DailyTotalsStore.self) private var dailyTotals
    @State private var isHovered = false

    private var isRunning: Bool { tracking.active?.taskId == task.id }
    private var canStart: Bool { availability.canStart(taskID: task.id) }
    private var showsStart: Bool { isHovered && pill.taskID != task.id && canStart }

    var body: some View {
        let total = dailyTotals.taskTotal(taskID: task.id)
        let shownRunning = !connection.stale && isRunning
        HStack(spacing: Spacing.small) {
            TaskRowIndicator(total: total, taskID: task.id, isRunning: shownRunning)
                .accessibilityIdentifier(shownRunning ? "tracking.active-task" : "task-sidebar.indicator.\(task.id)")
            VStack(alignment: .leading, spacing: Spacing.xxSmall) {
                Text(task.name)
                    .lineLimit(1)
                    .truncationMode(.tail)
                TaskRowSubtitle(task: task)
            }
            .padding(.vertical, Spacing.xSmall)
            Spacer(minLength: Spacing.xSmall)
            ZStack(alignment: .trailing) {
                TrackerDailyTotalText(total: total, taskID: task.id, isRunning: isRunning)
                    .opacity(showsStart ? 0 : 1)
                startButton
            }
            .animation(Motion.standard, value: showsStart)
        }
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
        .tag(task.id)
        .help(task.name)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("task-sidebar.task.\(task.id)")
        .accessibilityActions {
            if !task.archived && !isRunning {
                Button("Start \(task.name)") { tracking.startTracking(taskID: task.id) }
                    .disabled(!canStart)
            }
        }
        .contextMenu {
            TaskContextMenu(task: task, taskIsRunning: isRunning, canStartTracking: canStart)
        }
    }

    private var startButton: some View {
        let color = ColorRole.task(TaskColor.forTaskID(task.id))
        return Button {
            tracking.startTracking(taskID: task.id)
        } label: {
            Image(systemName: "play.fill")
                .font(TextRole.actionGlyph)
                .foregroundStyle(color)
                .frame(width: IconSize.button, height: IconSize.button)
                .background(color.opacity(Emphasis.hoverTint), in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .opacity(showsStart ? 1 : 0)
        .allowsHitTesting(showsStart)
        // Hidden, the button must not take keyboard focus and start a task nobody sees.
        .disabled(!showsStart)
        .help(tracking.active == nil ? "Start tracking \(task.name)" : "Stop the current timer and start \(task.name)")
        .accessibilityHidden(true)
    }
}

/// The row's color mark. It reads the task's total here, so a tick redraws the mark and not the whole row.
private struct TaskRowIndicator: View {
    let total: TaskDailyTotal
    let taskID: String
    let isRunning: Bool

    var body: some View {
        TaskIndicatorView(taskID: taskID, isRunning: isRunning, hasTimeToday: total.content?.hasTime == true)
    }
}

/// When the task last ran, or since when it runs. It reads the task's own values and the day, so a clock tick doesn't
/// redraw it.
private struct TaskRowSubtitle: View {
    let task: TaskItem
    @Environment(TrackingStore.self) private var tracking
    @Environment(DailyTotalsStore.self) private var dailyTotals

    var body: some View {
        Group {
            if let active = tracking.active, active.taskId == task.id {
                Text("Running since \(localTimestamp(active.start))")
            } else {
                Text(dailyTotals.lastTracked(task).text)
            }
        }
        .font(TextRole.caption)
        .foregroundStyle(.secondary)
        .lineLimit(1)
    }
}

/// Today's total while the task has time today or runs. Without a report, or with no time today, the row shows none.
/// It reads only the task's own model, so a tick redraws only the running task's total.
private struct TrackerDailyTotalText: View {
    let total: TaskDailyTotal
    let taskID: String
    let isRunning: Bool

    var body: some View {
        if let content = total.content, let seconds = content.shownSeconds(isRunning: isRunning) {
            let duration = DurationText(seconds: seconds)
            DurationLabel(duration: duration)
                .font(TextRole.duration())
                .foregroundStyle(.primary)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .help(content.explanation)
                .accessibilityLabel("Today's total: \(duration.hoursAndMinutes)\(duration.seconds)")
                .accessibilityIdentifier("task-sidebar.total.\(taskID)")
        }
    }
}
