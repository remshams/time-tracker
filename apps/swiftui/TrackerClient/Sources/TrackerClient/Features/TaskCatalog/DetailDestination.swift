/// What the main window's detail shows. The window derives it once from the catalog, and the detail pane, the window
/// title and the tracking pill all read it, so they can't disagree.
public enum DetailDestination: Equatable {
    /// The tracker confirmed that it has no tasks. The detail invites the user to create the first one, even while the
    /// day overview is selected.
    case noTasks
    case dayOverview
    case task(TaskItem)
    /// No task is selected, or the first task list is still loading.
    case nothingSelected

    public init(catalog: TaskCatalogStore) {
        if catalog.isConfirmedEmpty {
            self = .noTasks
        } else if catalog.showsDayOverview {
            self = .dayOverview
        } else if let task = catalog.selectedTask {
            self = .task(task)
        } else {
            self = .nothingSelected
        }
    }

    /// The window title, which the Window menu and VoiceOver read.
    public var title: String {
        switch self {
        case .dayOverview: "Day Overview"
        case .task(let task): task.name
        case .noTasks, .nothingSelected: "Time Tracker"
        }
    }

    /// Whether the toolbar shows the tracking pill. Without tasks, the empty state's button is the only action.
    public var showsTrackingPill: Bool { self != .noTasks }
}
