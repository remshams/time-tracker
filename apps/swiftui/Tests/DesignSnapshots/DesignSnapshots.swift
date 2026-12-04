import AppKit
import SwiftUI
import TrackerClient

// Renders the tracker window offscreen with fixture data and writes PNGs, so a design can be reviewed without
// launching the app or taking over the desktop. It replaces the Rust worker with an in-memory client.

private let fixtureNow = parseTimestamp("2026-11-13T15:42:10.000Z")!

private func stamp(_ offset: TimeInterval) -> String {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return formatter.string(from: fixtureNow.addingTimeInterval(offset))
}

private let hour: TimeInterval = 3600
private let day: TimeInterval = 86400

private let fixtureTasks: [TaskItem] = [
    TaskItem(id: "t1", name: "Checkout redesign", archived: false, latestStart: stamp(-1.2 * hour)),
    TaskItem(id: "t2", name: "Code review", archived: false, latestStart: stamp(-3.5 * hour)),
    TaskItem(id: "t3", name: "Team sync and planning", archived: false, latestStart: stamp(-5 * hour)),
    TaskItem(
        id: "t4", name: "Invoice export for the quarterly finance report", archived: false,
        latestStart: stamp(-1 * day)),
    TaskItem(id: "t5", name: "Support inbox", archived: false, latestStart: stamp(-2 * day)),
    TaskItem(id: "t6", name: "Database migration", archived: false, latestStart: stamp(-6 * day)),
    TaskItem(id: "t7", name: "Hiring interviews", archived: false, latestStart: nil),
    TaskItem(id: "t8", name: "Old landing page", archived: true, latestStart: stamp(-40 * day)),
]

private let fixtureActive = WorklogItem(id: "w-run", taskId: "t1", start: stamp(-1.2 * hour), end: nil)

private let fixtureHistory: [WorklogItem] = [
    fixtureActive,
    WorklogItem(id: "w2", taskId: "t1", start: stamp(-4.1 * hour), end: stamp(-2.9 * hour)),
    WorklogItem(id: "w3", taskId: "t1", start: stamp(-6.5 * hour), end: stamp(-5.25 * hour)),
    WorklogItem(id: "w4", taskId: "t1", start: stamp(-1 * day - 2 * hour), end: stamp(-1 * day + 0.5 * hour)),
    WorklogItem(id: "w5", taskId: "t1", start: stamp(-1 * day - 5 * hour), end: stamp(-1 * day - 3 * hour)),
    WorklogItem(id: "w6", taskId: "t1", start: stamp(-2 * day - 1 * hour), end: stamp(-2 * day + 1.75 * hour)),
    WorklogItem(id: "w7", taskId: "t1", start: stamp(-4 * day - 3 * hour), end: stamp(-4 * day - 2.5 * hour)),
    WorklogItem(id: "w8", taskId: "t1", start: stamp(-5 * day - 6 * hour), end: stamp(-5 * day - 1 * hour)),
    // 22:42 to 01:42 UTC, for the dialogs' overnight span. Its scenario opens it in UTC, so it crosses midnight in
    // every host time zone.
    WorklogItem(id: "w9", taskId: "t3", start: stamp(-1 * day + 7 * hour), end: stamp(-1 * day + 10 * hour)),
]

private let fixtureTotals: [TaskReportTotal] = [
    TaskReportTotal(taskId: "t1", durationMicroseconds: Int64(3.6 * hour * 1_000_000)),
    TaskReportTotal(taskId: "t2", durationMicroseconds: Int64(0.75 * hour * 1_000_000)),
    TaskReportTotal(taskId: "t3", durationMicroseconds: Int64(1.5 * hour * 1_000_000)),
]

/// Today's notes: the first and third tasks have one, the second and the archived task don't.
private let fixtureNotes: [String: String] = [
    "t1": "Moved invoice endpoints to the v2 schema\nFixed rounding bug in the tax calculation",
    "t3": """
        Estimated the Q1 reporting epics with the team
        - Split the export epic into the CSV, PDF and scheduled delivery stories, each with its own acceptance criteria
        - Agreed on "done" for the dashboards
        """,
]

/// The fixture totals plus half an hour on an archived task, for the notes page's "Archived" tag.
private let notesTotals =
    fixtureTotals + [TaskReportTotal(taskId: "t8", durationMicroseconds: Int64(0.5 * hour * 1_000_000))]

private struct Scenario {
    let name: String
    let tasks: [TaskItem]
    let active: WorklogItem?
    let select: String?
    /// Today's report rows.
    var totals = fixtureTotals
    /// Changes the stores once the window has loaded, such as opening today's notes. The capture shows the result.
    var setup: ((TrackerFeatures) -> Void)? = nil
    /// Shows the Copy day preview, which otherwise needs the pointer over the button.
    var showsCopyDayPreview = false
    /// Renders only the default window size.
    var defaultSizeOnly = false
    /// Shows every icon button as hovered, for reviewing the hover circle.
    var showsHover = false
    /// Opens a dialog once the window has loaded. The capture then shows the sheet over the window.
    var sheet: ((TrackerFeatures) -> Void)? = nil
    /// Also renders the sheet in the window that the native UI tests get on the CI runner, and fails the run when the
    /// sheet's bottom edge comes closer to that window's bottom edge than `sheetFitMargin`.
    var mustFitUITestWindow = false
}

private let scenarios: [Scenario] = [
    Scenario(name: "tracking", tasks: fixtureTasks, active: fixtureActive, select: "t1"),
    Scenario(name: "tracking-hover", tasks: fixtureTasks, active: fixtureActive, select: "t1", showsHover: true),
    Scenario(name: "idle", tasks: fixtureTasks, active: nil, select: "t2"),
    Scenario(name: "empty", tasks: [], active: nil, select: nil),
    Scenario(
        name: "notes-line", tasks: fixtureTasks, active: fixtureActive, select: "t1", totals: notesTotals,
        defaultSizeOnly: true),
    Scenario(
        name: "notes-page", tasks: fixtureTasks, active: fixtureActive, select: "t1", totals: notesTotals,
        setup: { $0.dailyNotes.openPage() }),
    Scenario(
        name: "notes-editing", tasks: fixtureTasks, active: fixtureActive, select: "t1", totals: notesTotals,
        setup: { features in
            features.dailyNotes.openPage()
            features.dailyNotes.edit("t2")
            features.dailyNotes.setDraftText("Reviewed the PDF export PR", for: "t2")
        }, defaultSizeOnly: true),
    Scenario(
        name: "notes-length-limit", tasks: fixtureTasks, active: fixtureActive, select: "t1", totals: notesTotals,
        setup: { features in
            features.dailyNotes.openPage()
            features.dailyNotes.edit("t2")
            let sentence = "Walked through the pagination fix, the font embedding change and the retry backoff. "
            let text = String(String(repeating: sentence, count: 30).prefix(1_986))
            features.dailyNotes.setDraftText(text, for: "t2")
        }, defaultSizeOnly: true),
    // A list in the editor: its wrapped lines start under the text after the marker.
    Scenario(
        name: "notes-editing-list", tasks: fixtureTasks, active: fixtureActive, select: "t1", totals: notesTotals,
        setup: { features in
            features.dailyNotes.openPage()
            features.dailyNotes.edit("t2")
            features.dailyNotes.setDraftText(
                """
                Reviewed the PDF export PR
                - Left comments on the retry backoff, the font embedding change and the pagination of long tables
                - Approved the fix
                -\u{20}
                """, for: "t2")
        }, defaultSizeOnly: true),
    // Both window sizes, so a preview wider than the narrow detail column shows up.
    Scenario(
        name: "notes-copy-preview", tasks: fixtureTasks, active: fixtureActive, select: "t1", totals: notesTotals,
        setup: { $0.dailyNotes.openPage() }, showsCopyDayPreview: true),
    // More rows than the preview shows, so it counts the rest.
    Scenario(
        name: "notes-copy-preview-long", tasks: fixtureTasks, active: fixtureActive, select: "t1",
        totals: fixtureTasks.map { TaskReportTotal(taskId: $0.id, durationMicroseconds: Int64(0.5 * hour * 1_000_000)) },
        setup: { $0.dailyNotes.openPage() }, showsCopyDayPreview: true),
    Scenario(
        name: "notes-copied-row", tasks: fixtureTasks, active: fixtureActive, select: "t1", totals: notesTotals,
        setup: { features in
            features.dailyNotes.openPage()
            _ = features.dailyNotes.copyRowText(taskID: "t1")
        }, defaultSizeOnly: true),
    Scenario(
        name: "notes-copied-day", tasks: fixtureTasks, active: fixtureActive, select: "t1", totals: notesTotals,
        setup: { features in
            features.dailyNotes.openPage()
            _ = features.dailyNotes.copyDay()
        }, defaultSizeOnly: true),
    // The fixture client reports every note save as a changed note.
    Scenario(
        name: "notes-conflict", tasks: fixtureTasks, active: fixtureActive, select: "t1", totals: notesTotals,
        setup: { features in
            features.dailyNotes.openPage()
            features.dailyNotes.edit("t2")
            features.dailyNotes.setDraftText("Reviewed the PDF export PR", for: "t2")
            features.dailyNotes.save("t2")
        }, defaultSizeOnly: true),
    Scenario(
        name: "notes-empty-day", tasks: fixtureTasks, active: nil, select: "t1", totals: [],
        setup: { $0.dailyNotes.openPage() }, defaultSizeOnly: true),
    Scenario(
        name: "sheet-task-new", tasks: fixtureTasks, active: fixtureActive, select: "t1",
        sheet: { features in
            features.taskCreation.open()
            features.taskCreation.setName("Quarterly planning")
        }),
    // The context menu renames a task that isn't selected, so the badge takes t4's color, not t1's.
    Scenario(
        name: "sheet-task-rename", tasks: fixtureTasks, active: fixtureActive, select: "t1",
        sheet: { $0.taskRename.open(taskID: "t4") }),
    // The fixture client rejects every write, so submitting shows the dialog's error.
    Scenario(
        name: "sheet-task-rename-error", tasks: fixtureTasks, active: fixtureActive, select: "t2",
        sheet: { features in
            features.taskRename.open(taskID: "t2")
            features.taskRename.setName("Code review and pairing")
            features.taskRename.submit()
        }),
    Scenario(
        name: "sheet-task-archive", tasks: fixtureTasks, active: fixtureActive, select: "t3",
        sheet: { $0.taskArchiving.openArchive(taskID: "t3") }),
    Scenario(
        name: "sheet-task-unarchive-error", tasks: fixtureTasks, active: fixtureActive, select: "t1",
        sheet: { $0.taskArchiving.unarchive(taskID: "t8") }),
    Scenario(
        name: "sheet-tasks-archive-inactive", tasks: fixtureTasks, active: fixtureActive, select: "t1",
        sheet: { $0.bulkTaskArchiving.open() }),
    Scenario(
        name: "sheet-tasks-archive-inactive-invalid", tasks: fixtureTasks, active: fixtureActive, select: "t1",
        sheet: { features in
            features.bulkTaskArchiving.open()
            features.bulkTaskArchiving.setDays("0")
        }),
    Scenario(
        name: "sheet-worklog-edit", tasks: fixtureTasks, active: fixtureActive, select: "t1",
        sheet: { $0.worklogCorrection.open(worklogID: "w2") }),
    Scenario(
        name: "sheet-worklog-edit-running", tasks: fixtureTasks, active: fixtureActive, select: "t1",
        sheet: { $0.worklogCorrection.open(worklogID: "w-run") }),
    Scenario(
        name: "sheet-worklog-edit-overnight", tasks: fixtureTasks, active: fixtureActive, select: "t3",
        sheet: { $0.worklogCorrection.open(worklogID: "w9", timezone: TimeZone(identifier: "UTC")!) }),
    Scenario(
        name: "sheet-worklog-delete", tasks: fixtureTasks, active: fixtureActive, select: "t1",
        sheet: { $0.worklogDeletion.open(worklogID: "w2") }),
    Scenario(
        name: "sheet-worklog-move", tasks: fixtureTasks, active: fixtureActive, select: "t1",
        sheet: { features in
            features.worklogMove.open(worklogID: "w2")
            features.worklogMove.select(taskID: "t2")
        }),
    Scenario(
        name: "sheet-worklog-move-running", tasks: fixtureTasks, active: fixtureActive, select: "t1",
        sheet: { $0.worklogMove.open(worklogID: "w-run") }),
    Scenario(
        name: "sheet-worklog-split", tasks: fixtureTasks, active: fixtureActive, select: "t1",
        sheet: { $0.worklogSplit.open(worklogID: "w2") }, mustFitUITestWindow: true),
    Scenario(
        name: "sheet-worklog-split-move", tasks: fixtureTasks, active: fixtureActive, select: "t1",
        sheet: { features in
            features.worklogSplit.open(worklogID: "w2")
            features.worklogSplit.setMovesHalf(true)
            features.worklogSplit.setMovedHalf(.later)
            features.worklogSplit.select(taskID: "t2")
        }, mustFitUITestWindow: true),
    Scenario(
        name: "sheet-worklog-split-running", tasks: fixtureTasks, active: fixtureActive, select: "t1",
        sheet: { $0.worklogSplit.open(worklogID: "w-run") }, mustFitUITestWindow: true),
    // The tallest states: a running worklog with the destination list and the note about the running timer.
    Scenario(
        name: "sheet-worklog-split-running-move", tasks: fixtureTasks, active: fixtureActive, select: "t1",
        sheet: { features in
            features.worklogSplit.open(worklogID: "w-run")
            features.worklogSplit.setMovesHalf(true)
            features.worklogSplit.setMovedHalf(.later)
            features.worklogSplit.select(taskID: "t2")
        }, mustFitUITestWindow: true),
    // The fixture client rejects every write, so confirming shows the dialog's error.
    Scenario(
        name: "sheet-worklog-split-running-move-error", tasks: fixtureTasks, active: fixtureActive, select: "t1",
        sheet: { features in
            features.worklogSplit.open(worklogID: "w-run")
            features.worklogSplit.setMovesHalf(true)
            features.worklogSplit.setMovedHalf(.later)
            // The search selects its first result once it has loaded, and a split needs that selection.
            Timer.scheduledTimer(withTimeInterval: 0.5, repeats: false) { _ in
                MainActor.assumeIsolated { features.worklogSplit.submit() }
            }
        }, mustFitUITestWindow: true),
    // The split time lies outside the worklog, so the validation message replaces both halves.
    Scenario(
        name: "sheet-worklog-split-running-move-invalid", tasks: fixtureTasks, active: fixtureActive, select: "t1",
        sheet: { features in
            features.worklogSplit.open(worklogID: "w-run")
            features.worklogSplit.setMovesHalf(true)
            features.worklogSplit.setSplitAt(Date().addingTimeInterval(-3 * hour))
        }, mustFitUITestWindow: true),
]

private struct FixtureClient: TrackerClient, ReportClient, DailyNotesClient {
    let tasks: [TaskItem]
    let active: WorklogItem?
    var totals = fixtureTotals

    private var resources: TaskListResources {
        TaskListResources(catalog: .init(value: tasks), tracking: .init(value: active))
    }

    private func unsupported() -> BridgeFailure { BridgeFailure(message: "The design snapshot is read-only.") }

    func openConfigured(_ settings: ConnectionSettings) async throws -> TaskListResources { resources }
    func test(_ settings: ConnectionSettings) async throws {}
    func connect(_ settings: ConnectionSettings) async throws -> TaskListResources { resources }
    func refreshTaskList(settings: ConnectionSettings) async throws -> TaskListResources { resources }
    func refreshTaskListWithTotals(settings: ConnectionSettings, start: String, end: String, now: String)
        async throws -> TaskListTotalsRefresh
    {
        let ids = Set(tasks.map(\.id))
        return TaskListTotalsRefresh(
            taskList: resources, report: TrackerReport(rows: totals.filter { ids.contains($0.taskId) }, now: now))
    }
    func createTask(name: String, occurredAt: String) async throws -> TaskCreationResult { throw unsupported() }
    func previewInactiveTasks(inactiveDays: Int, asOf: String) async throws -> InactiveTaskPreview {
        let inactive = tasks.filter { !$0.archived && ["t5", "t6", "t7"].contains($0.id) }
        return InactiveTaskPreview(asOf: asOf, inactiveDays: inactiveDays, tasks: inactive)
    }
    func archiveInactiveTasks(preview: InactiveTaskPreview) async throws -> InactiveTaskArchiveResult {
        throw unsupported()
    }
    func archiveTask(taskID: String, expectedName: String, occurredAt: String) async throws -> TaskCommandResult {
        throw unsupported()
    }
    func unarchiveTask(taskID: String, occurredAt: String) async throws -> TaskCommandResult { throw unsupported() }
    func renameTask(taskID: String, expectedName: String, name: String, occurredAt: String) async throws
        -> TaskCommandResult
    { throw unsupported() }
    func correctWorklog(expected: WorklogItem, replacementStart: String, replacementEnd: String?, occurredAt: String)
        async throws -> WorklogCorrectionResult
    { throw unsupported() }
    func moveCandidates(sourceTaskID: String, query: String) async throws -> [WorklogMoveCandidate] {
        tasks.filter { !$0.archived && $0.id != sourceTaskID }.map { WorklogMoveCandidate(id: $0.id, name: $0.name) }
    }
    func searchTasks(query: String) async throws -> [String] {
        tasks.filter { query.isEmpty || $0.name.localizedCaseInsensitiveContains(query) }.map(\.id)
    }
    func moveWorklog(expected: WorklogItem, destinationTaskID: String) async throws -> WorklogMoveResult {
        throw unsupported()
    }
    func splitWorklog(expected: WorklogItem, splitAt: String, move: WorklogSplitMove?, occurredAt: String) async throws
        -> WorklogSplitResult
    { throw unsupported() }
    func deleteWorklog(expected: WorklogItem) async throws -> WorklogDeletionResult { throw unsupported() }
    func startTracking(taskID: String, expectedActiveID: String?, occurredAt: String) async throws
        -> TrackingCommandResult
    { throw unsupported() }
    func stopTracking(worklogID: String, occurredAt: String) async throws -> TrackingCommandResult {
        throw unsupported()
    }
    func pauseTracking(worklogID: String, occurredAt: String) async throws -> TrackingPauseResult {
        throw unsupported()
    }
    func resumeTracking(taskID: String, occurredAt: String) async throws -> TrackingCommandResult {
        throw unsupported()
    }
    func history(taskID: String, cursor: String?) async throws -> HistoryPage {
        HistoryPage(worklogs: fixtureHistory.filter { $0.taskId == taskID }, nextCursor: nil, reset: false)
    }
    func dailyNotes(date: String) async throws -> [DailyNote] {
        fixtureNotes.map { DailyNote(taskId: $0.key, date: date, text: $0.value) }
    }
    func saveDailyNote(taskID: String, date: String, expectedText: String?, text: String?, occurredAt: String)
        async throws -> DailyNote
    {
        throw BridgeFailure(message: "Daily note changed in another client", kind: "note_changed")
    }
}

private struct FixedClock: TrackerClock {
    var now: Date { fixtureNow }
    var uptime: TimeInterval { 1000 }
}

private final class MemorySettings: ConnectionSettingsRepository {
    func load() -> ConnectionSettings? { .local }
    func save(_ settings: ConnectionSettings) {}
}

private final class MemoryPreferences: TrackingPreferencesRepository {
    func load() -> TrackingPreferences { TrackingPreferences() }
    func save(_ preferences: TrackingPreferences) {}
}

/// Stands in for the app runtime that `TrackerWindow` reads. The real one owns the Rust worker and the status item.
final class TrackerAppRuntime {
    let features: TrackerFeatures

    init(features: TrackerFeatures) {
        self.features = features
    }

    func installSceneOpener(_ openWindow: OpenWindowAction) {}
}

private func spinRunLoop(_ seconds: TimeInterval) {
    RunLoop.main.run(until: Date().addingTimeInterval(seconds))
}

/// The app's default window size and the minimum content size that `TrackerWindow` allows.
private let windowSizes = [NSSize(width: 1100, height: 760), NSSize(width: 760, height: 480)]

/// The window that the native UI tests get on the CI runner. A sheet can't be taller than its window.
private let uiTestWindowSize = NSSize(width: 1024, height: 674)

/// The least gap, in points, between a sheet's bottom edge and its window's bottom edge in `uiTestWindowSize`, so a
/// larger system font or one more line of text doesn't push the footer buttons out of the window.
private let sheetFitMargin: CGFloat = 24

/// Returns the PNG, whether it's flat (drawn in-process without glass because the screen was locked) and the gap
/// between the sheet's bottom edge and the window's bottom edge, or `nil` without a sheet.
private func render(_ scenario: Scenario, appearance: NSAppearance.Name, size: NSSize, to directory: URL) throws
    -> (url: URL, flat: Bool, sheetGap: CGFloat?)
{
    let client = FixtureClient(tasks: scenario.tasks, active: scenario.active, totals: scenario.totals)
    let features = TrackerFeatures(
        client: client, clock: FixedClock(), scheduler: RunLoopTrackerScheduler(), settings: MemorySettings(),
        trackingPreferences: MemoryPreferences(), reports: client, dailyNotes: client,
        calendar: Calendar(identifier: .gregorian))
    let runtime = TrackerAppRuntime(features: features)
    features.sync.start()
    features.sync.setWindowVisible(true)
    spinRunLoop(0.5)
    if let select = scenario.select { features.taskCatalog.select(select) }
    spinRunLoop(0.5)

    let root = TrackerWindow(runtime: runtime)
        .environment(features.taskCatalog)
        .environment(features.worklogHistory)
        .environment(features.connection)
        .environment(features.tracking)
        .environment(features.trackingPill)
        .environment(features.dailyTotals)
        .environment(features.dailyNotes)
        .environment(features.trackingAutomation)
        .environment(features.taskRename)
        .environment(features.taskArchiving)
        .environment(features.taskCreation)
        .environment(features.worklogDeletion)
        .environment(features.worklogMove)
        .environment(features.worklogSplit)
        .environment(features.bulkTaskArchiving)
        .environment(features.worklogCorrection)
        .environment(\.iconButtonsShowHover, scenario.showsHover)
        .environment(\.showsCopyDayPreview, scenario.showsCopyDayPreview)

    let controller = NSHostingController(rootView: root)
    controller.sceneBridgingOptions = [.toolbars, .title]
    let window = OffscreenWindow(
        contentRect: NSRect(origin: NSPoint(x: -20000, y: -20000), size: size),
        styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
        backing: .buffered, defer: false)
    window.titlebarAppearsTransparent = true
    window.toolbarStyle = .unified
    NSApplication.shared.appearance = NSAppearance(named: appearance)
    window.appearance = NSAppearance(named: appearance)
    window.contentViewController = controller
    window.setContentSize(size)
    window.setFrameOrigin(NSPoint(x: -20000, y: -20000))
    window.orderFrontRegardless()
    spinRunLoop(1.5)
    if let setup = scenario.setup {
        setup(features)
        spinRunLoop(1.5)
    }
    if let sheet = scenario.sheet {
        sheet(features)
        spinRunLoop(1.5)
    }
    let sheetGap = window.attachedSheet.map { $0.frame.minY - window.frame.minY }
    if let attached = window.attachedSheet, let sheetGap {
        let report = "fit: \(scenario.name) window \(Int(window.frame.width))x\(Int(window.frame.height)) "
            + "sheet \(Int(attached.frame.width))x\(Int(attached.frame.height)) bottom gap \(Int(sheetGap))"
        print(report)
    }

    // The check after the capture catches a screen that locked during it, which leaves the image blank.
    let lockedBefore = isScreenLocked()
    // A sheet that the window server doesn't return fails the whole capture, so no PNG shows the window without it.
    let image = lockedBefore ? nil : windowServerImage(of: window).flatMap { base -> CGImage? in
        guard let sheet = window.attachedSheet ?? popoverWindow(of: window) else { return base }
        return windowServerImage(of: sheet).map { composite($0, from: sheet, over: base, of: window) }
    }
    let lockedAfter = isScreenLocked()
    let flat: Bool
    var bitmap: NSBitmapImageRep
    if let image, !lockedAfter {
        flat = false
        bitmap = NSBitmapImageRep(cgImage: image)
    } else if lockedBefore || lockedAfter {
        flat = true
        bitmap = try inProcessImage(of: window)
        if let sheet = window.attachedSheet ?? popoverWindow(of: window), let base = bitmap.cgImage,
            let overlay = try inProcessImage(of: sheet).cgImage
        {
            bitmap = NSBitmapImageRep(cgImage: composite(overlay, from: sheet, over: base, of: window))
        }
    } else {
        throw BridgeFailure(message: "The window server returned no image for the snapshot window.")
    }
    let suffix = appearance == .darkAqua ? "dark" : "light"
    // The file name uses the window's final size, because SwiftUI adds the toolbar to the content's minimum height.
    let captured = window.frame.size
    func snapshotURL(flat: Bool) -> URL {
        directory.appendingPathComponent(
            "\(scenario.name)-\(suffix)\(flat ? "-flat" : "")-\(Int(captured.width))x\(Int(captured.height)).png")
    }
    let url = snapshotURL(flat: flat)
    guard let png = bitmap.representation(using: .png, properties: [:]) else {
        throw BridgeFailure(message: "AppKit couldn't encode the snapshot as a PNG.")
    }
    // A capture of the other kind from an earlier run would show older code next to this one. Deleting it first means
    // a failed delete leaves no new PNG that the flat-capture report would miss.
    let other = snapshotURL(flat: !flat)
    if FileManager.default.fileExists(atPath: other.path) { try FileManager.default.removeItem(at: other) }
    try png.write(to: url)
    print(url.path)
    window.orderOut(nil)
    window.close()
    features.sync.setWindowVisible(false)
    return (url, flat, sheetGap)
}

/// A Quick Track dialog state to render: the running worklog, the typed query and the arrow presses after it.
private struct QuickTrackScenario {
    let name: String
    let active: WorklogItem?
    var query = ""
    var moves: [Bool] = []
    /// Runs after the moves, such as opening the note card.
    var setup: ((QuickTrackStore) -> Void)? = nil
}

private let quickTrackScenarios: [QuickTrackScenario] = [
    QuickTrackScenario(name: "quick-track-tracking", active: fixtureActive),
    QuickTrackScenario(name: "quick-track-header", active: fixtureActive, moves: [false]),
    QuickTrackScenario(name: "quick-track-search", active: fixtureActive, query: "re"),
    QuickTrackScenario(name: "quick-track-idle", active: nil, moves: [true, true]),
    QuickTrackScenario(name: "quick-track-create", active: nil, query: "Quarterly planning"),
    QuickTrackScenario(name: "quick-track-notes", active: fixtureActive, moves: [true]),
    QuickTrackScenario(
        name: "quick-track-note-card", active: fixtureActive, moves: [true],
        setup: { store in
            store.openNote()
            store.setNoteText(
                "Reviewed the PDF export PR\n- Left comments on the retry backoff, the font embedding change and the "
                    + "pagination of long tables\n- Approved the fix")
        }),
    QuickTrackScenario(
        name: "quick-track-note-card-long", active: fixtureActive, moves: [true],
        setup: { store in
            store.openNote()
            store.setNoteText(
                (1...12).map { "- Reviewed part \($0) of the PDF export PR" }.joined(separator: "\n"))
        }),
    QuickTrackScenario(
        name: "quick-track-note-copied", active: fixtureActive, moves: [true, true],
        setup: { _ = $0.copyNoteRow() }),
]

/// Renders the Quick Track dialog in a borderless offscreen window over a plain backdrop, which stands in for the
/// app below it.
private func renderQuickTrack(_ scenario: QuickTrackScenario, appearance: NSAppearance.Name, to directory: URL)
    throws -> (url: URL, flat: Bool)
{
    let client = FixtureClient(tasks: fixtureTasks, active: scenario.active)
    let features = TrackerFeatures(
        client: client, clock: FixedClock(), scheduler: RunLoopTrackerScheduler(), settings: MemorySettings(),
        trackingPreferences: MemoryPreferences(), reports: client, dailyNotes: client,
        calendar: Calendar(identifier: .gregorian))
    features.sync.start()
    spinRunLoop(0.5)
    features.quickTrack.open()
    spinRunLoop(0.3)
    if !scenario.query.isEmpty { features.quickTrack.setQuery(scenario.query) }
    spinRunLoop(0.3)
    for down in scenario.moves { features.quickTrack.moveHighlight(down: down) }
    if let setup = scenario.setup {
        setup(features.quickTrack)
        spinRunLoop(0.3)
    }
    let root = QuickTrackView(store: features.quickTrack)
        .padding(Spacing.xxLarge)
        .background(Color(nsColor: .windowBackgroundColor))
    let hosting = NSHostingView(rootView: root)
    let size = hosting.fittingSize
    let window = OffscreenWindow(
        contentRect: NSRect(origin: NSPoint(x: -20000, y: -20000), size: size), styleMask: [.borderless],
        backing: .buffered, defer: false)
    NSApplication.shared.appearance = NSAppearance(named: appearance)
    window.appearance = NSAppearance(named: appearance)
    window.contentView = hosting
    window.setFrameOrigin(NSPoint(x: -20000, y: -20000))
    window.orderFrontRegardless()
    spinRunLoop(1)
    // A locked screen or a failed window server capture falls back to drawing in-process, which loses the glass.
    let image = isScreenLocked() ? nil : windowServerImage(of: window)
    let flat = image == nil || isScreenLocked()
    let bitmap: NSBitmapImageRep
    if let image, !flat {
        bitmap = NSBitmapImageRep(cgImage: image)
    } else {
        bitmap = try inProcessImage(of: window)
    }
    let suffix = appearance == .darkAqua ? "dark" : "light"
    func snapshotURL(flat: Bool) -> URL {
        directory.appendingPathComponent("\(scenario.name)-\(suffix)\(flat ? "-flat" : "").png")
    }
    let url = snapshotURL(flat: flat)
    guard let png = bitmap.representation(using: .png, properties: [:]) else {
        throw BridgeFailure(message: "AppKit couldn't encode the snapshot as a PNG.")
    }
    // A capture of the other kind from an earlier run would show older code next to this one.
    let other = snapshotURL(flat: !flat)
    if FileManager.default.fileExists(atPath: other.path) { try FileManager.default.removeItem(at: other) }
    try png.write(to: url)
    print(url.path)
    window.orderOut(nil)
    window.close()
    features.quickTrack.close()
    return (url, flat)
}

/// The window of a popover the window shows, such as the Copy day preview.
private func popoverWindow(of window: NSWindow) -> NSWindow? {
    let popover = NSApplication.shared.windows.first {
        $0 !== window && $0.isVisible && String(describing: type(of: $0)).contains("Popover")
    }
    return popover
}

/// AppKit moves a titled window back onto a screen when it's shown or resized, which put the snapshot windows on the
/// user's desktop. Keeping the requested frame leaves the window offscreen, and the window server still renders it.
private final class OffscreenWindow: NSWindow {
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

private typealias WindowImageFunction = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?

/// Asks the window server for the window's pixels, which include the glass sidebar and vibrant text that drawing the
/// views into a bitmap can't reproduce. The SDK hides `CGWindowListCreateImage`, but it still exists, and a process
/// may capture its own windows without the Screen Recording permission.
private func windowServerImage(of window: NSWindow) -> CGImage? {
    let handle = dlopen("/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics", RTLD_NOW)
    guard let symbol = dlsym(handle, "CGWindowListCreateImage") else { return nil }
    let createImage = unsafeBitCast(symbol, to: WindowImageFunction.self)
    let includingWindow: UInt32 = 1 << 3
    let boundsIgnoreFraming: UInt32 = 1 << 0
    let bestResolution: UInt32 = 1 << 3
    return createImage(
        .null, includingWindow, UInt32(window.windowNumber), boundsIgnoreFraming | bestResolution
    )?.takeRetainedValue()
}

/// Draws a sheet's image over its window's image at the sheet's position. Both images have the same scale.
private func composite(_ overlay: CGImage, from sheet: NSWindow, over base: CGImage, of window: NSWindow) -> CGImage {
    let scale = CGFloat(base.width) / window.frame.width
    guard
        let context = CGContext(
            data: nil, width: base.width, height: base.height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { return base }
    let canvas = CGRect(x: 0, y: 0, width: base.width, height: base.height)
    context.draw(base, in: canvas)
    // Core Graphics counts from the bottom left, like the window frames.
    let origin = CGPoint(
        x: (sheet.frame.minX - window.frame.minX) * scale, y: (sheet.frame.minY - window.frame.minY) * scale)
    context.draw(overlay, in: CGRect(origin: origin, size: CGSize(width: overlay.width, height: overlay.height)))
    return context.makeImage() ?? base
}

/// Draws the window's views into a bitmap. It works while the screen is locked, but only the window server composites
/// glass, so the sidebar list and the toolbar lose their glass, selection, and colors. `CALayer.render(in:)` is worse:
/// it leaves the whole sidebar blank.
private func inProcessImage(of window: NSWindow) throws -> NSBitmapImageRep {
    guard let frameView = window.contentView?.superview,
        let bitmap = frameView.bitmapImageRepForCachingDisplay(in: frameView.bounds)
    else {
        throw BridgeFailure(message: "AppKit couldn't create a bitmap for the snapshot window.")
    }
    frameView.cacheDisplay(in: frameView.bounds, to: bitmap)
    return bitmap
}

/// The window server stops compositing while the screen is locked and returns blank images. The run checks before and
/// after each capture, because the screen can lock while it runs.
private func isScreenLocked() -> Bool {
    let session = CGSessionCopyCurrentDictionary() as? [String: Any]
    return session?["CGSSessionScreenIsLocked"] as? Bool == true
}

/// Agents read this to tell the user which design checks the flat snapshots can't support.
private func reportFlatSnapshots(_ files: [URL]) {
    let names = files.map { "  \($0.lastPathComponent)" }.joined(separator: "\n")
    let message = """
        The screen was locked or the window server returned no image, so it didn't draw the snapshot window. \
        These \(files.count) snapshots \
        were drawn in-process instead and have "-flat" in their names:
        \(names)
        The detail pane, the worklog history, the sidebar's daily total and bar, the Active/Archived picker, and \
        the connection footer look as they do in the app. Content inside the glass is wrong: the sidebar and \
        toolbar have no glass, the selected task row is a solid black bar that hides its name and time, the task \
        color dots in the list and the tracking pill are white, and in dark mode the task list and pill text is \
        dark on a dark background. Don't judge the task list, the tracking pill, glass, vibrancy, or contrast \
        against the glass from these snapshots. Tell the user that these checks were skipped because the screen \
        was locked or the capture failed, or ask them to unlock the Mac and run the script again.

        """
    FileHandle.standardError.write(Data(message.utf8))
}

@main
struct DesignSnapshots {
    static func main() throws {
        let app = NSApplication.shared
        // Prohibited keeps the snapshot process out of the Dock and away from keyboard focus.
        app.setActivationPolicy(.prohibited)
        let arguments = CommandLine.arguments
        let directory = URL(fileURLWithPath: arguments.count > 1 ? arguments[1] : "design-snapshots")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var flatFiles: [URL] = []
        var misfits: [String] = []
        // A later capture can fail, and the agent still needs to know which checks the earlier flat ones skip.
        defer { if !flatFiles.isEmpty { reportFlatSnapshots(flatFiles) } }
        let onlyQuickTrack = arguments.count > 2 && arguments[2] == "--quick-track"
        // SNAPSHOT_FILTER limits the run to scenarios whose name starts with it, such as "sheet-".
        let filter = ProcessInfo.processInfo.environment["SNAPSHOT_FILTER"] ?? ""
        for scenario in quickTrackScenarios where scenario.name.hasPrefix(filter) {
            for appearance in [NSAppearance.Name.aqua, .darkAqua] {
                let (url, flat) = try renderQuickTrack(scenario, appearance: appearance, to: directory)
                if flat { flatFiles.append(url) }
            }
        }
        if onlyQuickTrack { return }
        for scenario in scenarios where scenario.name.hasPrefix(filter) {
            for appearance in [NSAppearance.Name.aqua, .darkAqua] {
                // A sheet looks the same at the window sizes, so its scenarios use the default size only, plus the UI test window
                // when they must fit it.
                let sizes =
                    scenario.defaultSizeOnly
                    ? [windowSizes[0]]
                    : scenario.sheet == nil
                        ? windowSizes
                        : scenario.mustFitUITestWindow ? [windowSizes[0], uiTestWindowSize] : [windowSizes[0]]
                for size in sizes {
                    let (url, flat, sheetGap) = try render(
                        scenario, appearance: appearance, size: size, to: directory)
                    if flat { flatFiles.append(url) }
                    if size == uiTestWindowSize, let sheetGap, sheetGap < sheetFitMargin {
                        misfits.append("\(url.lastPathComponent): the sheet ends \(Int(sheetGap)) pt above the bottom")
                    }
                }
            }
        }
        if !misfits.isEmpty {
            throw BridgeFailure(
                message: "These sheets come closer than \(Int(sheetFitMargin)) pt to the bottom of the "
                    + "\(Int(uiTestWindowSize.width))x\(Int(uiTestWindowSize.height)) UI test window:\n"
                    + misfits.joined(separator: "\n"))
        }
    }
}

enum TrackerSceneID {
    static let tracker = "tracker"
    static let settings = "settings"
}
