import AVFoundation
import AppKit
import ScreenCaptureKit

/// Records a video of the app that this library is loaded into. The driver loads it with DYLD_INSERT_LIBRARIES.
///
/// macOS lets an app record its own windows without the permission for screen recordings. So nobody has to grant
/// anything, no question can block the screen, and windows of other apps can't get into the video. Only another running
/// copy of the app can, because macOS compares bundle identifiers. Then there is no video. Don't choose single windows
/// instead: macOS asks for the permission then.
///
/// `VideoFiles` names the files through which the driver ends the recording and gets the video or an error.
private actor Recorder: NSObject, SCRecordingOutputDelegate, SCStreamDelegate {
    /// The end shows the problem, and GitHub limits the size of an attachment.
    private static let longest = CMTime(seconds: 60, preferredTimescale: 600)
    /// Room for the shadow of a window, in points.
    private static let margin = 24.0
    /// A constant, because the configuration doesn't keep it alive.
    private static let gray = CGColor(gray: 0.5, alpha: 1)

    private let files: VideoFiles
    private var stream: SCStream?
    private var display = CGRect.zero
    /// Everything that the app's windows covered at some time.
    private var shown = CGRect.null
    private var isFinished = false
    private var problem: (any Error)?

    static func waitForLaunch() {
        guard let path = ProcessInfo.processInfo.environment[VideoFiles.variable] else { return }
        // Programs that the app starts must not record too.
        unsetenv("DYLD_INSERT_LIBRARIES")
        unsetenv(VideoFiles.variable)
        NotificationCenter.default.addObserver(
            forName: NSApplication.didFinishLaunchingNotification, object: nil, queue: nil
        ) { _ in
            // Not on the main thread, so the video also shows an app that hangs.
            Task.detached { await Recorder(VideoFiles(video: URL(fileURLWithPath: path))).run() }
        }
    }

    private init(_ files: VideoFiles) { self.files = files }

    private func run() async {
        do {
            try await start()
            while !isFinished, !FileManager.default.fileExists(atPath: files.stop.path) {
                noteWindows()
                try refuseOtherCopies()
                try await Task.sleep(for: .milliseconds(100))
            }
            if !isFinished { try await stream?.stopCapture() }
            while !isFinished { try await Task.sleep(for: .milliseconds(20)) }
            if let problem { throw problem }
            try refuseOtherCopies()
            try await writeVideo()
        } catch {
            try? await stream?.stopCapture()
            try? error.localizedDescription.write(to: files.error, atomically: true, encoding: .utf8)
        }
        try? FileManager.default.removeItem(at: files.whole)
    }

    private func start() async throws {
        // Lists only what this process may record without a permission. That includes the wallpaper and the menu bar.
        let content = try await SCShareableContent.currentProcess
        let own = content.applications.filter { $0.processID == getpid() }
        guard let screen = content.displays.first(where: { $0.displayID == CGMainDisplayID() }), !own.isEmpty else {
            throw Problem("macOS doesn't offer the app's own windows for a recording.")
        }
        display = screen.frame
        let configuration = SCStreamConfiguration()
        configuration.width = screen.width
        configuration.height = screen.height
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: 30)
        configuration.backgroundColor = Self.gray
        let file = SCRecordingOutputConfiguration()
        file.outputURL = files.whole
        let stream = SCStream(
            filter: SCContentFilter(display: screen, including: own, exceptingWindows: []),
            configuration: configuration, delegate: self)
        try stream.addRecordingOutput(SCRecordingOutput(configuration: file, delegate: self))
        try await stream.startCapture()
        self.stream = stream
    }

    private func refuseOtherCopies() throws {
        guard let identifier = Bundle.main.bundleIdentifier else {
            throw Problem("The app has no bundle identifier, so other copies of it can't be found.")
        }
        let copies = NSRunningApplication.runningApplications(withBundleIdentifier: identifier)
        if copies.contains(where: { $0.processIdentifier != getpid() }) {
            throw Problem("Another copy of the app ran, and the video could show it.")
        }
    }

    private func noteWindows() {
        let windows = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]] ?? []
        for window in windows where window[kCGWindowOwnerPID as String] as? pid_t == getpid() {
            guard let bounds = window[kCGWindowBounds as String] as? NSDictionary,
                let frame = CGRect(dictionaryRepresentation: bounds)
            else { continue }
            shown = shown.union(frame.insetBy(dx: -Self.margin, dy: -Self.margin))
        }
    }

    /// Cuts the recording of the whole display down to the part that the app used, and to its last minute.
    private func writeVideo() async throws {
        let asset = AVURLAsset(url: files.whole)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else {
            throw Problem("The recording is empty.")
        }
        let duration = try await asset.load(.duration)
        let area = shown.intersection(display).integral
        guard !area.isEmpty else { throw Problem("The app showed no window.") }
        var layer = AVVideoCompositionLayerInstruction.Configuration(assetTrack: track)
        layer.setTransform(CGAffineTransform(translationX: -area.minX, y: -area.minY), at: .zero)
        let instruction = AVVideoCompositionInstruction.Configuration(
            layerInstructions: [AVVideoCompositionLayerInstruction(configuration: layer)],
            timeRange: CMTimeRange(start: .zero, duration: duration))
        let cut = AVVideoComposition.Configuration(
            frameDuration: CMTime(value: 1, timescale: 30),
            instructions: [AVVideoCompositionInstruction(configuration: instruction)],
            // H.264 needs even numbers.
            renderSize: CGSize(
                width: (area.width / 2).rounded(.up) * 2, height: (area.height / 2).rounded(.up) * 2))
        guard let export = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetHighestQuality) else {
            throw Problem("macOS can't cut the recording.")
        }
        export.videoComposition = AVVideoComposition(configuration: cut)
        export.timeRange = CMTimeRange(start: max(.zero, duration - Self.longest), end: duration)
        try await export.export(to: files.unfinished, as: .mp4)
        // The driver waits for the video, so it appears complete.
        try FileManager.default.moveItem(at: files.unfinished, to: files.video)
    }

    private func finished(_ error: (any Error)?) {
        problem = problem ?? error
        isFinished = true
    }

    nonisolated func recordingOutputDidFinishRecording(_ output: SCRecordingOutput) {
        Task { await finished(nil) }
    }

    nonisolated func recordingOutput(_ output: SCRecordingOutput, didFailWithError error: any Error) {
        Task { await finished(error) }
    }

    nonisolated func stream(_ stream: SCStream, didStopWithError error: any Error) {
        Task { await finished(error) }
    }
}

private struct Problem: LocalizedError {
    let errorDescription: String?

    init(_ text: String) { errorDescription = text }
}

/// macOS calls the functions in this section when it loads the library.
@section("__DATA_CONST,__mod_init_func,mod_init_funcs") @used
private let onLoad: @convention(c) () -> Void = { Recorder.waitForLaunch() }
