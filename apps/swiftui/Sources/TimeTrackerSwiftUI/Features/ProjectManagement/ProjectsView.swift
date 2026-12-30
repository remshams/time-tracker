import SwiftUI
import TrackerClient

/// The Projects dialog: a field that adds a project, then every project with its number of tasks and a rename button.
struct ProjectsSheet: View {
    @Environment(ProjectManagementStore.self) private var management

    var body: some View {
        // Escape in a text field dismisses the sheet before it reaches the rename's Cancel button, so a rename blocks
        // the dismissal.
        DialogSheet(
            title: "Projects", message: "Each task can belong to one project.", systemImage: "folder",
            width: DialogSize.wideWidth, isSubmitting: management.isSubmitting,
            isEditingInPlace: management.renamedProject != nil
        ) {
            NewProjectField()
            ProjectList()
                .frame(height: DialogSize.listHeight)
        } status: {
            DelayedProgressIndicator(
                isBusy: management.isSubmitting, title: "Saving project...", identifier: "projects.progress")
        } actions: {
            Button("Done") { management.cancel() }
                // During a rename its Cancel button takes Escape.
                .keyboardShortcut(management.renamedProject == nil ? .cancelAction : nil)
                .disabled(management.isSubmitting)
                .accessibilityIdentifier("projects.done")
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("projects.dialog")
    }
}

/// The field that adds a project, with its error below it.
private struct NewProjectField: View {
    @Environment(ProjectManagementStore.self) private var management
    @FocusState private var isFocused: Bool

    var body: some View {
        DialogSection(field: $isFocused) {
            HStack(spacing: Spacing.small) {
                TextField(
                    "New project",
                    text: Binding(get: { management.newName }, set: { management.setNewName($0) }),
                    prompt: Text("New project")
                )
                .textFieldStyle(.plain)
                .font(TextRole.body)
                .disableAutocorrection(true)
                .focused($isFocused)
                .onSubmit { management.add() }
                .accessibilityIdentifier("projects.new-name")
                Button("Add") { management.add() }
                    .disabled(!management.canAdd)
                    .accessibilityIdentifier("projects.add")
            }
        } footer: {
            if let error = management.addError {
                DialogErrorLabel(message: error, identifier: "projects.add-error")
            }
        }
        .onAppear { isFocused = true }
    }
}

private struct ProjectList: View {
    @Environment(ProjectManagementStore.self) private var management
    @Environment(ProjectStore.self) private var projects

    var body: some View {
        let open = projects.openProjects
        if open.isEmpty {
            VStack(spacing: Spacing.small) {
                Text("No projects yet")
                    .font(TextRole.heading)
                    .accessibilityIdentifier("projects.empty")
                Text("Name your first project above.")
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollViewReader { scroll in
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(open) { project in
                            // The divider is part of the row, so the row's ID stands for one view to scroll to.
                            VStack(spacing: 0) {
                                if project.id != open.first?.id { Divider() }
                                Group {
                                    if management.renamedProject?.id == project.id {
                                        ProjectRenameRow()
                                    } else {
                                        ProjectRow(project: project)
                                    }
                                }
                                .padding(.vertical, Spacing.xSmall)
                                .frame(minHeight: DialogSize.field)
                            }
                            .id(project.id)
                        }
                    }
                    // The names line up with the text in the field above.
                    .dialogInset()
                }
                // The error makes the row taller, which can push it out of the list's visible part.
                .onChange(of: management.renameError) {
                    guard let project = management.renamedProject else { return }
                    scroll.scrollTo(project.id)
                }
            }
        }
    }
}

private struct ProjectRow: View {
    let project: ProjectItem
    @Environment(ProjectManagementStore.self) private var management

    var body: some View {
        let count = management.taskCount(of: project)
        HStack(spacing: Spacing.medium) {
            Text(project.name)
                .lineLimit(1)
                .truncationMode(.tail)
                .help(project.name)
                .accessibilityIdentifier("projects.name.\(project.id)")
            Spacer(minLength: Spacing.small)
            Text("\(count) \(count == 1 ? "task" : "tasks")")
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .fixedSize()
                .accessibilityIdentifier("projects.count.\(project.id)")
            Button {
                management.beginRename(project)
            } label: {
                Label("Rename \(project.name)", systemImage: "pencil")
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.icon(.compact))
            .disabled(management.isSubmitting)
            .help("Rename project")
            .accessibilityIdentifier("projects.rename.\(project.id)")
        }
    }
}

/// The renamed project's name as a field in its row, with its error below it.
private struct ProjectRenameRow: View {
    @Environment(ProjectManagementStore.self) private var management
    @FocusState private var isFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.xSmall) {
            HStack(spacing: Spacing.small) {
                TextField(
                    "Project name",
                    text: Binding(get: { management.changedName }, set: { management.setChangedName($0) })
                )
                .textFieldStyle(.roundedBorder)
                .disableAutocorrection(true)
                .focused($isFocused)
                .onSubmit { management.saveRename() }
                .accessibilityIdentifier("projects.changed-name")
                Button("Cancel") { management.cancelRename() }
                    .keyboardShortcut(.cancelAction)
                    .disabled(management.isSubmitting)
                    .accessibilityIdentifier("projects.cancel-rename")
                Button("Save") { management.saveRename() }
                    .disabled(!management.canSaveRename)
                    .accessibilityIdentifier("projects.save-rename")
            }
            if let error = management.renameError {
                DialogErrorLabel(message: error, identifier: "projects.rename-error")
            }
        }
        // In a sheet that is already open, the field can't take the focus in the update that adds it. The focus would stay
        // in New project, and the text typed next would add a project.
        .onAppear { Task { isFocused = true } }
    }
}
