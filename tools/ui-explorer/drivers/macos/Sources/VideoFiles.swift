import Foundation

/// What the driver and the recorder in the app must agree on. Both are built with this file.
struct VideoFiles {
    /// Names the video for the recorder.
    static let variable = "UI_EXPLORER_VIDEO"

    /// Appears once the video is complete.
    let video: URL

    /// The driver creates it to end the recording.
    var stop: URL { video.appendingPathExtension("stop") }
    /// Says why there is no video.
    var error: URL { video.appendingPathExtension("error") }
    /// The recording before it is cut.
    var whole: URL { video.deletingPathExtension().appendingPathExtension("whole.mp4") }
    /// The video while the recorder writes it.
    var unfinished: URL { video.deletingPathExtension().appendingPathExtension("cut.mp4") }

    func removeAll() {
        for file in [video, stop, error, whole, unfinished] { try? FileManager.default.removeItem(at: file) }
    }
}
