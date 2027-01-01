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
            TaskProjectChoices(tasks: [task])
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

/// Opens the project choices for several tasks.
struct TasksProjectMenu: View {
    let tasks: [TaskItem]
    @Environment(TaskMoveStore.self) private var move

    var body: some View {
        Menu("Move to project") {
            TaskProjectChoices(tasks: tasks)
        }
        .menuStyle(.button)
        .buttonStyle(.bordered)
        .buttonBorderShape(.capsule)
        .buttonSizing(.fitted)
        .disabled(!move.canMove)
        .accessibilityIdentifier("selected-tasks.move")
    }
}

/// The project choices as a submenu of a task's context menu, for the task or the ones selected together.
struct TaskProjectSubmenu: View {
    let tasks: [TaskItem]
    @Environment(TaskMoveStore.self) private var move

    var body: some View {
        Menu(tasks.count == 1 ? "Project" : "Move \(tasks.count) tasks to project") { TaskProjectChoices(tasks: tasks) }
            .disabled(!move.canMove)
    }
}

/// The projects with a checkmark at the one that all tasks have, then "No project" and "New project…". Archived projects
/// take no tasks, so they aren't listed.
private struct TaskProjectChoices: View {
    let tasks: [TaskItem]
    @Environment(ProjectStore.self) private var projects
    @Environment(TaskMoveStore.self) private var move

    var body: some View {
        let open = projects.openProjects
        ForEach(open) { project in choice(project.name, projectID: project.id) }
        if !open.isEmpty { Divider() }
        choice("No project", projectID: nil)
        Divider()
        Button("New project…") { move.openNewProject(for: tasks) }
    }

    private func choice(_ title: String, projectID: String?) -> some View {
        Toggle(
            title,
            isOn: Binding(
                get: { tasks.allSatisfy { $0.projectId == projectID } }, set: { _ in move.move(tasks, to: projectID) }))
    }
}
