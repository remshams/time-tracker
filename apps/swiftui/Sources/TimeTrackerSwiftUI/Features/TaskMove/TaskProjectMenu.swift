import SwiftUI
import TrackerClient

/// The task's project under its name, as a capsule that opens the project choices.
struct TaskProjectMenu: View {
    let task: TaskItem
    @Environment(ProjectStore.self) private var projects
    @Environment(TaskMoveStore.self) private var move

    var body: some View {
        let name = projects.project(of: task)?.name ?? "No project"
        Menu {
            TaskProjectChoices(task: task)
        } label: {
            Text(name).lineLimit(1).truncationMode(.tail)
        }
        .menuStyle(.button)
        .buttonStyle(.bordered)
        .buttonBorderShape(.capsule)
        .buttonSizing(.fitted)
        .controlSize(.small)
        .disabled(!move.canMove)
        .help(name)
        .accessibilityLabel("Project")
        .accessibilityValue(name)
        .accessibilityIdentifier("task-details.project")
    }
}

/// The project choices as a submenu of the task's context menu.
struct TaskProjectSubmenu: View {
    let task: TaskItem
    @Environment(TaskMoveStore.self) private var move

    var body: some View {
        Menu("Project") { TaskProjectChoices(task: task) }
            .disabled(!move.canMove)
    }
}

/// The projects with a checkmark at the task's own, then "No project" and "New project…". Archived projects take no
/// tasks, so they aren't listed.
private struct TaskProjectChoices: View {
    let task: TaskItem
    @Environment(ProjectStore.self) private var projects
    @Environment(TaskMoveStore.self) private var move

    var body: some View {
        let open = projects.openProjects
        ForEach(open) { project in choice(project.name, projectID: project.id) }
        if !open.isEmpty { Divider() }
        choice("No project", projectID: nil)
        Divider()
        Button("New project…") { move.openNewProject(for: task) }
    }

    private func choice(_ title: String, projectID: String?) -> some View {
        Toggle(
            title,
            isOn: Binding(get: { task.projectId == projectID }, set: { _ in move.move(task, to: projectID) }))
    }
}
