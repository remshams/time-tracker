import AppKit
import Carbon.HIToolbox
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
            .modifier(
                FailureAlert(
                    title: "Could not change tracking", message: { tracking.showsAlert ? tracking.error : nil },
                    dismiss: tracking.dismissError)
            )
            .modifier(
                FailureAlert(
                    title: "Could not move the task", message: { taskMove.moveError },
                    dismiss: taskMove.dismissMoveError)
            )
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

/// Shows why a request failed while `message` returns a text. Return and Escape both close the alert.
private struct FailureAlert: ViewModifier {
    let title: String
    let message: () -> String?
    let dismiss: () -> Void
    // An alert button takes one key only. Without a role it's Return, so this catches Escape.
    @State private var escapeMonitor: Any?
    @Environment(PresentationGate.self) private var gate

    func body(content: Content) -> some View {
        content
            .alert(title, isPresented: Binding(get: { message() != nil }, set: { if !$0 { dismiss() } })) {
                Button("OK") {}
            } message: {
                Text(message() ?? "Please try again.")
            }
            .onChange(of: message() != nil, initial: true) { _, isPresented in
                stopCatchingEscape()
                if isPresented { catchEscape() }
            }
            .onDisappear(perform: stopCatchingEscape)
    }

    private func catchEscape() {
        escapeMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            // An alert is a sheet to AppKit. An open editor, which the alert waits for, Quick Track and the menus keep
            // their own Escape.
            guard Int(event.keyCode) == kVK_Escape, event.window?.isSheet == true, !gate.showsSheet else {
                return event
            }
            dismiss()
            return nil
        }
    }

    private func stopCatchingEscape() {
        if let escapeMonitor { NSEvent.removeMonitor(escapeMonitor) }
        escapeMonitor = nil
    }
}
