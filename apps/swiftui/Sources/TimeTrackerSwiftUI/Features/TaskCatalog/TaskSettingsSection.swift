import SwiftUI
import TrackerClient

/// The Settings section for tasks: their order, which the sidebar and the menu bar both follow, and the project that
/// new tasks go to.
struct TaskSettingsSection: View {
    @Environment(TaskCatalogStore.self) private var catalog
    @Environment(ProjectStore.self) private var projects

    var body: some View {
        Section("Tasks") {
            Picker(
                "Task order",
                selection: Binding(
                    get: { catalog.taskOrder },
                    set: { catalog.setTaskOrder($0) }
                )
            ) {
                ForEach(TaskOrder.allCases) { order in
                    Text(order.title).tag(order)
                }
            }
            .accessibilityIdentifier("settings.task-order")
            Text("Tasks with no logged time appear last when ordering by time.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Picker(
                "Default project",
                selection: Binding(
                    get: { projects.defaultProject?.id },
                    set: { projects.setDefaultProject(id: $0) }
                )
            ) {
                Text("No project").tag(String?.none)
                if !projects.openProjects.isEmpty { Divider() }
                ForEach(projects.openProjects) { project in
                    Text(project.name).tag(String?.some(project.id))
                }
            }
            .accessibilityIdentifier("settings.default-project")
            Text("New tasks go to this project unless you choose another one.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
