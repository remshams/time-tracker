import SwiftUI
import TrackerClient

/// Names the new project that a task moves to. Once the project is saved, a failed move leaves only the move to repeat.
struct NewProjectSheet: View {
    @Environment(TaskMoveStore.self) private var move

    var body: some View {
        let isCreated = move.createdProject != nil
        TaskNameSheet(
            title: "New project", message: "Move \"\(move.task?.name ?? "")\" to a new project",
            systemImage: "folder.badge.plus", tint: .task(id: move.task?.id),
            footer: "The task moves with all its time.", fieldTitle: "Project name", identifier: "new-project",
            isNameFixed: isCreated,
            name: Binding(
                get: { move.newProjectName }, set: { move.setNewProjectName($0) }
            ), actionTitle: isCreated ? "Move" : "Create and move",
            progressTitle: "Moving task...", isSubmitting: move.isSubmitting,
            canSubmit: move.canSubmit, error: move.error,
            focusesNameAfterError: move.error != nil && !isCreated,
            cancel: move.cancel, submit: move.submit
        ) {}
    }
}
