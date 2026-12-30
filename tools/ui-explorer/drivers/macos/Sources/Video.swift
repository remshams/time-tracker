import Foundation

/// The driver's side of `Recorder.swift`, which records the app from the inside.
@MainActor
struct Video {
    let files: VideoFiles

    init(path: String) { files = VideoFiles(video: URL(fileURLWithPath: path)) }

    /// What the app needs to record itself.
    func environment() -> [String: String] {
        // An earlier launch of the session left them.
        files.removeAll()
        return [
            "DYLD_INSERT_LIBRARIES": ProcessInfo.processInfo.environment["UI_EXPLORER_RECORDER"] ?? "",
            VideoFiles.variable: files.video.path,
        ]
    }

    /// Ends the recording and waits until its file is complete.
    func finish() throws {
        try Data().write(to: files.stop)
        let deadline = Date().addingTimeInterval(30)
        while Date() < deadline {
            if FileManager.default.fileExists(atPath: files.video.path) { return }
            if let reason = try? String(contentsOf: files.error, encoding: .utf8) { throw DriverError(reason) }
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
        throw DriverError("The app didn't finish its recording in time.")
    }
}
