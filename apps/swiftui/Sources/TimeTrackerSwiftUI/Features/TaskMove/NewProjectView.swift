import SwiftUI
import TrackerClient

/// Names the new project that one or several tasks move to. Once the project is saved, a failed move leaves only the
/// missing moves to repeat.
struct NewProjectSheet: View {
    @Environment(TaskMoveStore.self) private var move

    var body: some View {
        let isCreated = move.createdProject != nil
        // The only task, or nil for several.
        let task = move.tasks.count == 1 ? move.tasks.first : nil
        TaskNameSheet(
            title: "New project",
            message: "Move \(task.map { "\"\($0.name)\"" } ?? "\(move.tasks.count) tasks") to a new project",
            systemImage: "folder.badge.plus", tint: .task(id: task?.id),
            footer: task == nil ? "The tasks move with all their time." : "The task moves with all its time.",
            fieldTitle: "Project name", identifier: "new-project",
            isNameFixed: isCreated,
            name: Binding(
                get: { move.newProjectName }, set: { move.setNewProjectName($0) }
            ), actionTitle: isCreated ? "Move" : "Create and move",
            progressTitle: task == nil ? "Moving tasks..." : "Moving task...", isSubmitting: move.isSubmitting,
            canSubmit: move.canSubmit, error: move.error,
            focusesNameAfterError: move.error != nil && !isCreated,
            cancel: move.cancel, submit: move.submit
        ) {}
    }
}
