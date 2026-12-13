import AppKit
import TrackerClient

// AppKit can resolve a dynamic color off the main thread, so nothing here is isolated to the main actor.
nonisolated extension TaskColor {
    /// The task color as a dynamic color that switches with the Light and Dark appearance.
    var nativeColor: NSColor {
        NSColor(name: nil) { @Sendable appearance in
            let channels = rgb(darkAppearance: appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua)
            return NSColor(srgbRed: channels.red, green: channels.green, blue: channels.blue, alpha: 1)
        }
    }
}
