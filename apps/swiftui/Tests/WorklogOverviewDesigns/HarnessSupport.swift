import AppKit
import SwiftUI
import TrackerClient

// Renders the worklog overview design proposals offscreen and writes PNGs. Each design file defines
// `designScenarios`; render.sh compiles this harness with exactly one design file. The designs aren't wired to the
// app: they read `OverviewFixture` and may reuse the app's views and stores through `DesignContext`.

let fixtureNow = parseTimestamp("2026-11-13T15:42:10.000Z")!

func stamp(_ offset: TimeInterval) -> String {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return formatter.string(from: fixtureNow.addingTimeInterval(offset))
}

let hour: TimeInterval = 3600
let day: TimeInterval = 86400

let fixtureTasks: [TaskItem] = [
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

/// A fixture worklog's ID. The Rust core's worklog days need real worklog UUIDs.
func worklogID(_ number: Int) -> String {
    "00000000-0000-4000-8000-\(String(format: "%012d", number))"
}

let fixtureActive = WorklogItem(id: worklogID(1), taskId: "t1", start: stamp(-1.2 * hour), end: nil)

let fixtureHistory: [WorklogItem] = [
    fixtureActive,
    WorklogItem(id: worklogID(2), taskId: "t1", start: stamp(-4.1 * hour), end: stamp(-2.9 * hour)),
    WorklogItem(id: worklogID(3), taskId: "t1", start: stamp(-6.5 * hour), end: stamp(-5.25 * hour)),
    WorklogItem(id: worklogID(4), taskId: "t1", start: stamp(-1 * day - 2 * hour), end: stamp(-1 * day + 0.5 * hour)),
    WorklogItem(id: worklogID(5), taskId: "t1", start: stamp(-1 * day - 5 * hour), end: stamp(-1 * day - 3 * hour)),
    WorklogItem(id: worklogID(6), taskId: "t1", start: stamp(-2 * day - 1 * hour), end: stamp(-2 * day + 1.75 * hour)),
    WorklogItem(id: worklogID(7), taskId: "t1", start: stamp(-4 * day - 3 * hour), end: stamp(-4 * day - 2.5 * hour)),
    WorklogItem(id: worklogID(8), taskId: "t1", start: stamp(-5 * day - 6 * hour), end: stamp(-5 * day - 1 * hour)),
    // 22:42 to 01:42 UTC, for the dialogs' overnight span. Its scenario opens it in UTC, so it crosses midnight in
    // every host time zone.
    WorklogItem(id: worklogID(9), taskId: "t3", start: stamp(-1 * day + 7 * hour), end: stamp(-1 * day + 10 * hour)),
]

let fixtureTotals: [TaskReportTotal] = [
    TaskReportTotal(taskId: "t1", durationMicroseconds: Int64(3.6 * hour * 1_000_000)),
    TaskReportTotal(taskId: "t2", durationMicroseconds: Int64(0.75 * hour * 1_000_000)),
    TaskReportTotal(taskId: "t3", durationMicroseconds: Int64(1.5 * hour * 1_000_000)),
]

struct FixtureClient: TrackerClient, ReportClient {
    let tasks: [TaskItem]
    let active: WorklogItem?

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
            taskList: resources, report: TrackerReport(rows: fixtureTotals.filter { ids.contains($0.taskId) }, now: now)
        )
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
}

struct FixedClock: TrackerClock {
    var now: Date { fixtureNow }
    var uptime: TimeInterval { 1000 }
}

final class MemorySettings: ConnectionSettingsRepository {
    func load() -> ConnectionSettings? { .local }
    func save(_ settings: ConnectionSettings) {}
}

final class MemoryPreferences: TrackingPreferencesRepository {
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

func spinRunLoop(_ seconds: TimeInterval) {
    RunLoop.main.run(until: Date().addingTimeInterval(seconds))
}

final class OffscreenWindow: NSWindow {
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

typealias WindowImageFunction = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?

/// Asks the window server for the window's pixels, which include the glass sidebar and vibrant text that drawing the
/// views into a bitmap can't reproduce. The SDK hides `CGWindowListCreateImage`, but it still exists, and a process
/// may capture its own windows without the Screen Recording permission.
func windowServerImage(of window: NSWindow) -> CGImage? {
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
func composite(_ overlay: CGImage, from sheet: NSWindow, over base: CGImage, of window: NSWindow) -> CGImage {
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
func inProcessImage(of window: NSWindow) throws -> NSBitmapImageRep {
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
func isScreenLocked() -> Bool {
    let session = CGSessionCopyCurrentDictionary() as? [String: Any]
    return session?["CGSSessionScreenIsLocked"] as? Bool == true
}

enum TrackerSceneID {
    static let tracker = "tracker"
    static let settings = "settings"
}
