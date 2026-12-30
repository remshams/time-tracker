import SwiftUI
import TrackerClient

/// The app's menu commands. ⌘0 shows the day overview and gives it the keyboard, and opens the tracker window when it is
/// closed. ⌘[, ⌘] and ⌘T step through its days only while the overview is selected and no sheet shows; otherwise the
/// items are disabled and the keys reach the focused view.
struct TrackerApplicationMenus: Commands {
    let runtime: TrackerAppRuntime
    private let creation: TaskCreationStore
    private let navigation: NavigationStore
    private let dayOverview: DayOverviewStore
    private let presentationGate: PresentationGate
    @Environment(\.openWindow) private var openWindow

    init(runtime: TrackerAppRuntime) {
        self.runtime = runtime
        creation = runtime.features.taskCreation
        navigation = runtime.features.navigation
        dayOverview = runtime.features.dayOverview
        presentationGate = runtime.features.presentationGate
    }

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New Task") {
                revealTracker()
                creation.open()
            }
            .keyboardShortcut("n")
            .disabled(!presentationGate.canPresent)
        }

        CommandGroup(replacing: .appSettings) {
            Button("Settings...") { openWindow(id: TrackerSceneID.settings) }
                .keyboardShortcut(",")
        }

        CommandGroup(before: .sidebar) {
            Button("Day Overview") {
                // Before the window opens, so its sidebar leaves the focus to the overview.
                navigation.showDayOverview(focused: true)
                revealTracker()
            }
            .keyboardShortcut("0")
            // Only the shown overview steps its days: the empty state can hide a selected overview. A sheet over the
            // overview keeps its worklog, so the days don't change behind it.
            let stepsDays = navigation.destination == .dayOverview && !presentationGate.showsSheet
            Button("Previous Day") { dayOverview.selectPreviousDay() }
                .keyboardShortcut("[")
                .disabled(!stepsDays || !dayOverview.canSelectPreviousDay)
            Button("Next Day") { dayOverview.selectNextDay() }
                .keyboardShortcut("]")
                .disabled(!stepsDays || !dayOverview.canSelectNextDay)
            Button("Today") { dayOverview.selectToday() }
                .keyboardShortcut("t")
                .disabled(!stepsDays || dayOverview.isTodaySelected)
            Divider()
        }

        CommandGroup(after: .windowArrangement) {
            // ⌘0 belongs to the day overview, which shows this window too.
            Button("Show Time Tracker") { revealTracker() }
        }
    }

    /// Brings the tracker window to the front, or opens it when it is closed.
    private func revealTracker() {
        runtime.installSceneOpener(openWindow)
        runtime.showTracker()
    }
}
