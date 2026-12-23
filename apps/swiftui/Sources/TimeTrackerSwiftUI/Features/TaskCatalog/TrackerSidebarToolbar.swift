import SwiftUI
import TrackerClient

struct TrackerSidebarToolbar: View {
    @Environment(TaskCreationStore.self) private var creation
    @Environment(ProjectManagementStore.self) private var projectManagement
    @Environment(BulkTaskArchivingStore.self) private var bulkArchiving
    @Environment(PresentationGate.self) private var gate

    var body: some View {
        Button {
            creation.open()
        } label: {
            Label("New task", systemImage: "plus")
        }
        .disabled(!gate.canPresent)
        .help("New task")

        Button {
            projectManagement.open()
        } label: {
            Label("Projects", systemImage: "folder")
        }
        .disabled(!gate.canPresent)
        .help("Projects")
        .accessibilityIdentifier("projects.open")

        Button {
            bulkArchiving.open()
        } label: {
            Label("Archive inactive tasks", systemImage: "archivebox")
        }
        .disabled(!gate.canPresent)
        .help("Archive inactive tasks")
        .accessibilityIdentifier("bulk-archive.open")
    }
}
