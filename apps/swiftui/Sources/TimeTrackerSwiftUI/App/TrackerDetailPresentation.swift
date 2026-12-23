import SwiftUI
import TrackerClient

struct TrackerDetailPresentation: View {
    let destination: DetailDestination
    @Environment(TrackingStore.self) private var tracking
    @Environment(TaskCreationStore.self) private var taskCreation
    @Environment(TaskRenameStore.self) private var taskRename
    @Environment(TaskMoveStore.self) private var taskMove
    @Environment(ProjectManagementStore.self) private var projectManagement
    @Environment(WorklogCorrectionStore.self) private var worklogCorrection
    @Environment(WorklogMoveStore.self) private var worklogMove
    @Environment(WorklogSplitStore.self) private var worklogSplit
    @Environment(WorklogDeletionStore.self) private var worklogDeletion
    @Environment(BulkTaskArchivingStore.self) private var bulkTaskArchiving
    @Environment(TaskArchivingStore.self) private var taskArchiving

    private var trackingFailurePresented: Binding<Bool> {
        Binding(
            get: { tracking.error != nil },
            set: {
                if !$0 { tracking.dismissError() }
            })
    }

    private var moveFailurePresented: Binding<Bool> {
        Binding(
            get: { taskMove.moveError != nil },
            set: {
                if !$0 { taskMove.dismissMoveError() }
            })
    }

    var body: some View {
        detail
            .background {
                EditorSheet(
                    isPresented: { taskCreation.isPresented },
                    cancel: taskCreation.cancel
                ) {
                    TaskCreationSheet()
                }
                EditorSheet(
                    isPresented: { taskRename.isPresented },
                    cancel: taskRename.cancel
                ) {
                    TaskRenameSheet()
                }
                EditorSheet(
                    isPresented: { taskMove.isPresented },
                    cancel: taskMove.cancel
                ) {
                    NewProjectSheet()
                }
                EditorSheet(
                    isPresented: { projectManagement.isPresented },
                    cancel: projectManagement.cancel
                ) {
                    ProjectsSheet()
                }
                EditorSheet(
                    isPresented: { worklogCorrection.isPresented },
                    cancel: worklogCorrection.cancel
                ) {
                    WorklogCorrectionSheet()
                }
                EditorSheet(
                    isPresented: { worklogMove.isPresented },
                    cancel: worklogMove.cancel
                ) {
                    WorklogMoveSheet()
                }
                EditorSheet(
                    isPresented: { worklogSplit.isPresented },
                    cancel: worklogSplit.cancel
                ) {
                    WorklogSplitSheet()
                }
                EditorSheet(
                    isPresented: { worklogDeletion.isPresented },
                    cancel: worklogDeletion.cancel
                ) {
                    WorklogDeletionSheet()
                }
                EditorSheet(
                    isPresented: { bulkTaskArchiving.isPresented },
                    cancel: bulkTaskArchiving.cancel
                ) {
                    BulkTaskArchivingSheet()
                }
                EditorSheet(
                    isPresented: { taskArchiving.isPresented },
                    cancel: taskArchiving.cancel
                ) {
                    TaskArchivingSheet()
                }
            }
            .alert("Could not change tracking", isPresented: trackingFailurePresented) {
                Button("OK", role: .cancel) { tracking.dismissError() }
            } message: {
                Text(tracking.error ?? "Please try again.")
            }
            .alert("Could not move the task", isPresented: moveFailurePresented) {
                Button("OK", role: .cancel) { taskMove.dismissMoveError() }
            } message: {
                Text(taskMove.moveError ?? "Please try again.")
            }
    }
}

extension TrackerDetailPresentation {
    /// Each destination fills the detail from its top leading corner, on the window's background.
    fileprivate var detail: some View {
        Group {
            switch destination {
            case .noTasks: EmptyTasksView()
            case .dayOverview: DayOverviewView()
            case .task(let task): TaskDetails(task: task)
            case .nothingSelected: NoTaskSelected()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(.background)
    }
}

/// Presents one editor's sheet.
/// `isPresented` is a closure, so the sheet binding reads the editor state and the window body doesn't.
private struct EditorSheet<Content: View>: View {
    let isPresented: () -> Bool
    let cancel: () -> Void
    let content: () -> Content

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .sheet(
                isPresented: Binding(
                    get: { isPresented() },
                    set: { if !$0 { cancel() } }
                )
            ) {
                content()
            }
    }
}
