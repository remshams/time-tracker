import SwiftUI
import TrackerClient

/// The app's menu commands. ⌘0 shows the day overview, and opens the tracker window first when it is closed. ⌘[, ⌘]
/// and ⌘T step through its days only while the overview is selected and no sheet shows; otherwise the items are
/// disabled and the keys reach the focused view.
struct TrackerApplicationMenus: Commands {
    let runtime: TrackerAppRuntime
    private let creation: TaskCreationStore
    private let catalog: TaskCatalogStore
    private let dayOverview: DayOverviewStore
    private let presentationGate: PresentationGate
    @Environment(\.openWindow) private var openWindow

    init(runtime: TrackerAppRuntime) {
        self.runtime = runtime
        creation = runtime.features.taskCreation
        catalog = runtime.features.taskCatalog
        dayOverview = runtime.features.dayOverview
        presentationGate = runtime.features.presentationGate
    }

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New Task") {
                runtime.installSceneOpener(openWindow)
                runtime.showTracker()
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
                runtime.installSceneOpener(openWindow)
                runtime.showTracker()
                catalog.selectDayOverview()
            }
            .keyboardShortcut("0")
            // A sheet over the overview keeps its worklog, so the days don't change behind it.
            let stepsDays = catalog.showsDayOverview && !presentationGate.showsSheet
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
            Button("Show Time Tracker") {
                runtime.installSceneOpener(openWindow)
                runtime.showTracker()
            }
        }
    }
}
