import SwiftUI
import TrackerClient

struct TaskCreationSheet: View {
    @Environment(TaskCreationStore.self) private var creation

    var body: some View {
        TaskNameSheet(
            title: "New task", message: "Add a task to track time against.", systemImage: "plus",
            name: Binding(
                get: { creation.name }, set: { creation.setName($0) }
            ), actionTitle: "Create",
            progressTitle: "Creating task...", isSubmitting: creation.isSubmitting,
            canSubmit: creation.canSubmit, error: creation.error,
            focusesNameAfterError: creation.refusedField == .name,
            cancel: creation.cancel, submit: creation.submit
        ) {
            DialogRow("Project") { TaskCreationProjectPicker() }
            if creation.project == .new {
                NewProjectNameField()
            }
        }
    }
}

/// The projects, "No project" and "New project…".
private struct TaskCreationProjectPicker: View {
    @Environment(TaskCreationStore.self) private var creation
    @Environment(ProjectStore.self) private var projects

    var body: some View {
        let open = projects.openProjects
        Picker("Project", selection: Binding(get: { creation.project }, set: { creation.setProject($0) })) {
            ForEach(open) { project in
                Text(project.name).tag(TaskCreationProject.existing(project.id))
            }
            if !open.isEmpty { Divider() }
            Text("No project").tag(TaskCreationProject.none)
            Divider()
            Text("New project…").tag(TaskCreationProject.new)
        }
        .labelsHidden()
        .accessibilityIdentifier("task-creation.project")
    }
}

/// The name of the project that Create saves before the task. It takes the focus when it appears and when it is refused.
private struct NewProjectNameField: View {
    @Environment(TaskCreationStore.self) private var creation
    @FocusState private var isFocused: Bool

    var body: some View {
        DialogSection(field: $isFocused) {
            TextField(
                "Project name",
                text: Binding(get: { creation.newProjectName }, set: { creation.setNewProjectName($0) }),
                prompt: Text("Project name")
            )
            .textFieldStyle(.plain)
            .font(TextRole.body)
            .disableAutocorrection(true)
            .focused($isFocused)
            .accessibilityIdentifier("task-creation.project-name")
        }
        .onAppear { isFocused = true }
        .onChange(of: creation.refusedField) { if creation.refusedField == .newProjectName { isFocused = true } }
    }
}
