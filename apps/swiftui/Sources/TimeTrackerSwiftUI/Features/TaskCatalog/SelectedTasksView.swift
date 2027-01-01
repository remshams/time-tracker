import SwiftUI
import TrackerClient

/// The detail while several tasks are selected: their number, a menu that moves them, and each one's name and project
/// in the sidebar's order.
struct SelectedTasksView: View {
    let tasks: [TaskItem]
    @Environment(ProjectStore.self) private var projects

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: Spacing.small) {
                Text("\(tasks.count) tasks selected")
                    .font(TextRole.display)
                    .lineLimit(1)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("selected-tasks.count")
                TasksProjectMenu(tasks: tasks)
            }
            .padding(Spacing.xLarge)
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: Spacing.medium) {
                    ForEach(tasks) { task in
                        SelectedTaskRow(task: task, projectName: projects.project(of: task)?.name ?? "No project")
                    }
                }
                .padding(Spacing.xLarge)
            }
        }
    }
}

private struct SelectedTaskRow: View {
    let task: TaskItem
    let projectName: String

    var body: some View {
        HStack(spacing: Spacing.small) {
            Circle()
                .fill(ColorRole.task(TaskColor.forTaskID(task.id)))
                .frame(width: IconSize.marker, height: IconSize.marker)
            VStack(alignment: .leading, spacing: Spacing.xxSmall) {
                Text(task.name)
                    .help(task.name)
                Text(projectName)
                    .font(TextRole.caption)
                    .foregroundStyle(.secondary)
                    .help(projectName)
            }
            .lineLimit(1)
            .truncationMode(.tail)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(task.name), \(projectName)")
        .accessibilityIdentifier("selected-tasks.task.\(task.id)")
    }
}
