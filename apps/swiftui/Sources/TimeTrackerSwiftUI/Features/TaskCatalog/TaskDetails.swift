import SwiftUI
import TrackerClient

/// The selected task's header and worklogs.
struct TaskDetails: View {
    let task: TaskItem

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            TaskHeader(task: task)
            Divider()
            WorklogHistorySection(taskID: task.id)
        }
        .detailPane()
    }
}

/// The detail while no task is selected: "Select a task" once the task list arrived, and nothing while it loads.
struct NoTaskSelected: View {
    @Environment(TaskCatalogStore.self) private var catalog

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.large) {
            WorklogHistoryError()
            if catalog.loaded {
                Label("Select a task", systemImage: "checklist")
                    .font(TextRole.placeholder)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(Spacing.xLarge)
        .detailPane()
    }
}

extension View {
    /// Fills the detail from its top leading corner, on the window's background.
    func detailPane() -> some View {
        frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(.background)
    }
}
