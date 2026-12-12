import AppKit
import SwiftUI
import TrackerClient

// MARK: - Fixture data for the overview

/// One worklog as the overview shows it. `end` is nil while it runs.
struct OverviewEntry: Identifiable, Hashable {
    let id: String
    let taskID: String
    let taskName: String
    let start: Date
    let end: Date?

    var color: Color { ColorRole.task(TaskColor.forTaskID(taskID)) }
    var isRunning: Bool { end == nil }
    func duration(now: Date = OverviewFixture.now) -> TimeInterval { (end ?? now).timeIntervalSince(start) }
}

/// A local calendar day with its worklogs, oldest first. A worklog that crosses midnight appears in both days with
/// its full start and end, like the Rust core's worklog days.
struct OverviewDay: Identifiable, Hashable {
    let date: Date
    let entries: [OverviewEntry]
    var id: Date { date }
    var isToday: Bool { OverviewFixture.calendar.isDate(date, inSameDayAs: OverviewFixture.now) }

    /// The time worked inside this day, with the parts of overnight worklogs that fall outside it cut off.
    func total(now: Date = OverviewFixture.now) -> TimeInterval {
        let dayEnd = OverviewFixture.calendar.date(byAdding: .day, value: 1, to: date)!
        return entries.reduce(0) { sum, entry in
            let start = max(entry.start, date)
            let end = min(entry.end ?? now, dayEnd)
            return sum + max(0, end.timeIntervalSince(start))
        }
    }

    /// Total per task inside this day, longest first.
    func totalsByTask(now: Date = OverviewFixture.now) -> [(taskID: String, taskName: String, duration: TimeInterval)] {
        let dayEnd = OverviewFixture.calendar.date(byAdding: .day, value: 1, to: date)!
        var totals: [String: (String, TimeInterval)] = [:]
        for entry in entries {
            let part = max(0, min(entry.end ?? now, dayEnd).timeIntervalSince(max(entry.start, date)))
            totals[entry.taskID, default: (entry.taskName, 0)].1 += part
        }
        return totals.map { ($0.key, $0.value.0, $0.value.1) }.sorted { $0.duration > $1.duration }
    }
}

/// Today is Friday 13 November 2026 and it's 16:42 in Europe/Berlin (render.sh sets TZ). The numbers match the real
/// sidebar: 5:51 today, Checkout redesign 3:36 and running since 15:30, Team sync 1:30, Code review 0:45. Sunday is
/// empty; Wednesday has an overnight worklog into Thursday; Saturday has a short weekend session.
enum OverviewFixture {
    static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Berlin")!
        calendar.firstWeekday = 2
        return calendar
    }()
    static let now = fixtureNow

    static let tasks: [String: String] = Dictionary(uniqueKeysWithValues: fixtureTasks.map { ($0.id, $0.name) })

    private static func at(_ dayOffset: Int, _ hour: Int, _ minute: Int) -> Date {
        let today = calendar.startOfDay(for: now)
        let day = calendar.date(byAdding: .day, value: dayOffset, to: today)!
        return calendar.date(bySettingHour: hour, minute: minute, second: 0, of: day)!
    }

    private static var counter = 100
    private static func entry(_ taskID: String, _ start: Date, _ end: Date?) -> OverviewEntry {
        counter += 1
        return OverviewEntry(id: "w\(counter)", taskID: taskID, taskName: tasks[taskID]!, start: start, end: end)
    }

    /// Today's worklogs: a lunch gap 12:27–13:12, a gap 14:51–15:30 and the running one.
    static let today: [OverviewEntry] = [
        entry("t3", at(0, 9, 27), at(0, 10, 12)),
        entry("t1", at(0, 10, 12), at(0, 11, 42)),
        entry("t3", at(0, 11, 42), at(0, 12, 27)),
        entry("t2", at(0, 13, 12), at(0, 13, 57)),
        entry("t1", at(0, 13, 57), at(0, 14, 51)),
        entry("t1", at(0, 15, 30), nil),
    ]

    private static let overnight = entry("t4", at(-2, 22, 30), at(-1, 0, 40))

    /// Today first, then the six days before it, newest first.
    static let days: [OverviewDay] = [
        OverviewDay(date: at(0, 0, 0), entries: today),
        OverviewDay(
            date: at(-1, 0, 0),
            entries: [
                overnight,
                entry("t4", at(-1, 8, 45), at(-1, 10, 30)),
                entry("t2", at(-1, 10, 30), at(-1, 11, 15)),
                entry("t1", at(-1, 13, 0), at(-1, 15, 30)),
                entry("t3", at(-1, 15, 45), at(-1, 16, 20)),
                entry("t1", at(-1, 16, 20), at(-1, 18, 5)),
            ]),
        OverviewDay(
            date: at(-2, 0, 0),
            entries: [
                entry("t3", at(-2, 9, 0), at(-2, 10, 0)),
                entry("t5", at(-2, 10, 10), at(-2, 12, 30)),
                entry("t1", at(-2, 14, 0), at(-2, 15, 0)),
                entry("t2", at(-2, 15, 15), at(-2, 16, 0)),
                overnight,
            ]),
        OverviewDay(
            date: at(-3, 0, 0),
            entries: [
                entry("t1", at(-3, 8, 30), at(-3, 12, 0)),
                entry("t2", at(-3, 13, 0), at(-3, 14, 15)),
                entry("t5", at(-3, 14, 15), at(-3, 15, 0)),
                entry("t1", at(-3, 15, 0), at(-3, 17, 30)),
            ]),
        OverviewDay(
            date: at(-4, 0, 0),
            entries: [
                entry("t3", at(-4, 9, 30), at(-4, 10, 30)),
                entry("t4", at(-4, 10, 45), at(-4, 12, 15)),
                entry("t5", at(-4, 13, 30), at(-4, 17, 0)),
            ]),
        OverviewDay(date: at(-5, 0, 0), entries: []),
        OverviewDay(date: at(-6, 0, 0), entries: [entry("t6", at(-6, 10, 0), at(-6, 12, 0))]),
    ]

    static var todayDay: OverviewDay { days[0] }
}

// MARK: - Scenarios

/// What a design can reach: the app's real stores with fixture data, so it may reuse `TrackerSidebar`,
/// `TrackingPillView` and the other app views next to its own.
struct DesignContext {
    let features: TrackerFeatures
    let runtime: TrackerAppRuntime
}

enum DesignChrome {
    /// A titled window with a unified toolbar, like the main window. `size` sets the content size.
    case window(NSSize)
    /// A borderless window sized to the view, over the window background color, for panels and popovers.
    case panel
}

struct DesignScenario {
    /// File name stem, such as "a-today".
    let name: String
    var chrome: DesignChrome = .window(NSSize(width: 1100, height: 760))
    /// Selects a task in the real catalog before rendering; nil leaves no selection.
    var select: String? = "t1"
    let root: (DesignContext) -> AnyView
}

extension View {
    /// Injects every store the app's views read, as the real window does.
    func trackerEnvironment(_ features: TrackerFeatures) -> some View {
        self
            .environment(features.taskCatalog)
            .environment(features.worklogHistory)
            .environment(features.connection)
            .environment(features.tracking)
            .environment(features.trackingPill)
            .environment(features.dailyTotals)
            .environment(features.trackingAutomation)
            .environment(features.taskRename)
            .environment(features.taskArchiving)
            .environment(features.taskCreation)
            .environment(features.worklogDeletion)
            .environment(features.worklogMove)
            .environment(features.worklogSplit)
            .environment(features.bulkTaskArchiving)
            .environment(features.worklogCorrection)
            .environment(\.timeZone, OverviewFixture.calendar.timeZone)
            .environment(\.calendar, OverviewFixture.calendar)
    }
}

// MARK: - Rendering

private func render(_ scenario: DesignScenario, appearance: NSAppearance.Name, to directory: URL) throws -> URL {
    let client = FixtureClient(tasks: fixtureTasks, active: fixtureActive)
    let features = TrackerFeatures(
        client: client, rules: RustWorklogRules(), clock: FixedClock(), scheduler: RunLoopTrackerScheduler(),
        settings: MemorySettings(), trackingPreferences: MemoryPreferences(), reports: client,
        calendar: OverviewFixture.calendar)
    let runtime = TrackerAppRuntime(features: features)
    features.sync.start()
    features.sync.setWindowVisible(true)
    spinRunLoop(0.5)
    if let select = scenario.select { features.taskCatalog.select(select) }
    spinRunLoop(0.5)

    let context = DesignContext(features: features, runtime: runtime)
    let root = scenario.root(context).trackerEnvironment(features)
    NSApplication.shared.appearance = NSAppearance(named: appearance)
    let window: NSWindow
    switch scenario.chrome {
    case .window(let size):
        let controller = NSHostingController(rootView: root)
        controller.sceneBridgingOptions = [.toolbars, .title]
        window = OffscreenWindow(
            contentRect: NSRect(origin: NSPoint(x: -20000, y: -20000), size: size),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false)
        window.titlebarAppearsTransparent = true
        window.toolbarStyle = .unified
        window.appearance = NSAppearance(named: appearance)
        window.contentViewController = controller
        window.setContentSize(size)
    case .panel:
        let hosting = NSHostingView(
            rootView: root.padding(Spacing.xxLarge).background(Color(nsColor: .windowBackgroundColor)))
        window = OffscreenWindow(
            contentRect: NSRect(origin: NSPoint(x: -20000, y: -20000), size: hosting.fittingSize),
            styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: appearance)
        window.contentView = hosting
    }
    window.setFrameOrigin(NSPoint(x: -20000, y: -20000))
    window.orderFrontRegardless()
    spinRunLoop(1.5)

    let image = isScreenLocked() ? nil : windowServerImage(of: window)
    let flat = image == nil || isScreenLocked()
    let bitmap = try image.map { NSBitmapImageRep(cgImage: $0) } ?? inProcessImage(of: window)
    let suffix = appearance == .darkAqua ? "dark" : "light"
    let url = directory.appendingPathComponent("\(scenario.name)-\(suffix)\(flat ? "-flat" : "").png")
    guard let png = bitmap.representation(using: .png, properties: [:]) else {
        throw BridgeFailure(message: "AppKit couldn't encode the snapshot as a PNG.")
    }
    try png.write(to: url)
    print(url.path)
    window.orderOut(nil)
    window.close()
    features.sync.setWindowVisible(false)
    return url
}

@main
struct WorklogOverviewDesigns {
    static func main() throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        let arguments = CommandLine.arguments
        let directory = URL(fileURLWithPath: arguments.count > 1 ? arguments[1] : "design-renders")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let filter = ProcessInfo.processInfo.environment["SNAPSHOT_FILTER"] ?? ""
        var flat: [String] = []
        for scenario in designScenarios where scenario.name.hasPrefix(filter) {
            for appearance in [NSAppearance.Name.aqua, .darkAqua] {
                let url = try render(scenario, appearance: appearance, to: directory)
                if url.lastPathComponent.contains("-flat") { flat.append(url.lastPathComponent) }
            }
        }
        if !flat.isEmpty {
            FileHandle.standardError.write(
                Data(
                    ("The screen was locked, so these were drawn in-process without glass: "
                        + flat.joined(separator: ", ") + "\n").utf8))
        }
    }
}
