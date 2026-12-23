import SwiftUI
import TrackerClient

struct TaskContextMenu: View {
    let task: TaskItem?
    var taskIsRunning = false
    var canStartTracking = false
    @Environment(TrackingStore.self) private var tracking
    @Environment(TaskCreationStore.self) private var creation
    @Environment(TaskRenameStore.self) private var rename
    @Environment(TaskArchivingStore.self) private var archiving
    @Environment(PresentationGate.self) private var gate

    var body: some View {
        Button("New task") { creation.open() }
            .disabled(!gate.canPresent)
        if let task {
            if !task.archived && !taskIsRunning {
                Button("Start Tracking") { tracking.startTracking(taskID: task.id) }
                    .disabled(!canStartTracking)
            }
            Button("Edit name") { rename.open(task: task) }
                .disabled(!gate.canPresent)
            TaskProjectSubmenu(task: task)

            Divider()
            if task.archived {
                Button("Unarchive task") { archiving.unarchive(taskID: task.id) }
                    .disabled(!archiving.canUnarchive(taskID: task.id))
            } else {
                Button("Archive task...") { archiving.openArchive(task: task) }
                    .disabled(!archiving.canArchive(taskID: task.id))
                    .help(taskIsRunning ? "Stop tracking before archiving this task" : "Archive this task")
            }
        }
    }
}
