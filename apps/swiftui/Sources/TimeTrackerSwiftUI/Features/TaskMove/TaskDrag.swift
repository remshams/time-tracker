import CoreTransferable
import SwiftUI
import TrackerClient
import UniformTypeIdentifiers

/// A task that the user drags in the sidebar. Its own content type, which Info.plist declares, keeps text and files of
/// other apps from being dropped on a project, and tasks from being dropped elsewhere.
private struct DraggedTask: Codable, Transferable {
    let id: String

    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: UTType(exportedAs: "com.timetracker.swiftui.task"))
    }
}

extension View {
    /// Lets the user drag `task`. The sidebar's list drags all selected tasks with it when it is one of them.
    func draggable(_ task: TaskItem) -> some View { modifier(TaskDragSource(task: task)) }

    /// Moves the tasks dropped on this view to the project `projectID`, or to none when it is `nil`. `isTargeted` tells
    /// whether a drag is over the view.
    func movesDroppedTasks(to projectID: String?, isTargeted: @escaping (Bool) -> Void) -> some View {
        modifier(TaskDropDestination(projectID: projectID, isTargeted: isTargeted))
    }
}

/// The task's name on a card, as an image. macOS draws the preview of a list's row in Light appearance and without
/// shapes, so the default preview has black text on a dark window, and a view of its own loses the card.
private struct TaskDragPreview: View {
    let name: String
    let colorScheme: ColorScheme

    var body: some View {
        if let image { Image(nsImage: image) }
    }

    private var image: NSImage? {
        let renderer = ImageRenderer(
            content: Text(name)
                .lineLimit(1)
                .padding(.horizontal, Spacing.medium)
                .padding(.vertical, Spacing.small)
                .background(.background, in: RoundedRectangle(cornerRadius: CornerRadius.medium))
                .environment(\.colorScheme, colorScheme))
        renderer.scale = 2
        // Cuts a long name off, so the card doesn't cover the sidebar.
        renderer.proposedSize.width = 240
        return renderer.nsImage
    }
}

private struct TaskDragSource: ViewModifier {
    let task: TaskItem
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        content.draggable(DraggedTask(id: task.id)) { TaskDragPreview(name: task.name, colorScheme: colorScheme) }
    }
}

private struct TaskDropDestination: ViewModifier {
    let projectID: String?
    let isTargeted: (Bool) -> Void
    @Environment(TaskCatalogStore.self) private var catalog
    @Environment(TaskMoveStore.self) private var move

    func body(content: Content) -> some View {
        content.dropDestination(
            for: DraggedTask.self,
            action: { dragged, _ in
                guard move.canMove else { return false }
                let taskIDs = Set(dragged.map(\.id))
                move.move(catalog.tasks.filter { taskIDs.contains($0.id) }, to: projectID)
                return true
            }, isTargeted: isTargeted)
    }
}
