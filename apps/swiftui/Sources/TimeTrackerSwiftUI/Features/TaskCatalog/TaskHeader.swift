import SwiftUI
import TrackerClient

/// The selected task's name on one line, its project, today's total or when it last ran, the auto-pause status, and the Rename and
/// Archive buttons at the trailing edge. Running and idle tasks share one layout.
struct TaskHeader: View {
    let task: TaskItem
    @Environment(TrackingAutomationStore.self) private var automation
    @Environment(ProjectStore.self) private var projects

    var body: some View {
        HStack(alignment: .top, spacing: Spacing.large) {
            VStack(alignment: .leading, spacing: Spacing.xxSmall) {
                Text(task.name)
                    .font(TextRole.display)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .textSelection(.enabled)
                    .help(task.name)
                    .accessibilityIdentifier("task-details.name")
                HStack(spacing: Spacing.small) {
                    if let project = projects.project(of: task) {
                        Text(project.name)
                            .font(TextRole.detailEmphasis)
                            .lineLimit(1)
                            .help(project.name)
                            .accessibilityLabel("Project \(project.name)")
                            .accessibilityIdentifier("task-details.project")
                    }
                    // A long project name gives way to the time.
                    TaskHeaderSubtitleText(task: task).layoutPriority(1)
                }
                if let status = automation.statusText {
                    Text(status)
                        .font(TextRole.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            TaskHeaderActions(task: task)
        }
        .padding(Spacing.xLarge)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("task-details.task.\(task.id)")
    }
}

/// Today's total, or when the task last ran. It reads the task's own total and the day, so a tick redraws only this
/// line.
private struct TaskHeaderSubtitleText: View {
    let task: TaskItem
    @Environment(TrackingStore.self) private var tracking
    @Environment(DailyTotalsStore.self) private var dailyTotals

    var body: some View {
        let subtitle = TaskHeaderSubtitle(
            total: dailyTotals.taskTotal(taskID: task.id).content,
            isRunning: tracking.active?.taskId == task.id,
            lastTracked: dailyTotals.lastTracked(task))
        Group {
            switch subtitle {
            case .today(let seconds):
                // The total takes the primary color, like the row's, and its seconds stay dimmed.
                let total = DurationLabel.text(DurationText(seconds: seconds))
                    .font(TextRole.duration(.subheadline))
                    .foregroundStyle(.primary)
                Text("\(total) today")
            case .lastTracked(let text):
                Text(text)
            }
        }
        .font(TextRole.detail)
        .foregroundStyle(.secondary)
        .lineLimit(1)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(subtitle.accessibilityLabel)
        .accessibilityIdentifier("task-details.subtitle")
    }
}

/// Rename and Archive, or Unarchive, as icon-only buttons.
private struct TaskHeaderActions: View {
    let task: TaskItem
    @Environment(TrackingStore.self) private var tracking
    @Environment(TaskArchivingStore.self) private var archiving
    @Environment(TaskRenameStore.self) private var rename
    @Environment(PresentationGate.self) private var gate

    var body: some View {
        let canChangeArchive =
            task.archived ? archiving.canUnarchive(taskID: task.id) : archiving.canArchive(taskID: task.id)
        HStack(spacing: Spacing.xSmall) {
            Button {
                rename.open(task: task)
            } label: {
                Label("Edit task name", systemImage: "pencil")
            }
            .disabled(!gate.canPresent)
            .help("Edit task name")

            Button {
                if task.archived {
                    archiving.unarchive(taskID: task.id)
                } else {
                    archiving.openArchive(task: task)
                }
            } label: {
                Label(
                    task.archived ? "Unarchive task" : "Archive task",
                    systemImage: task.archived ? "archivebox.fill" : "archivebox")
            }
            .disabled(!canChangeArchive)
            .help(
                !task.archived && tracking.active?.taskId == task.id
                    ? "Stop tracking before archiving this task"
                    : task.archived ? "Unarchive this task" : "Archive this task")
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.icon(.large))
        .imageScale(.large)
    }
}
