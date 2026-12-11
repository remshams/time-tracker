import SwiftUI
import TrackerClient

struct TrackerSidebarToolbar: View {
    @Environment(TaskCreationStore.self) private var creation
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
            bulkArchiving.open()
        } label: {
            Label("Archive inactive tasks", systemImage: "archivebox")
        }
        .disabled(!gate.canPresent)
        .help("Archive inactive tasks")
        .accessibilityIdentifier("bulk-archive.open")
    }
}
