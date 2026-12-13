import Foundation

/// A task's color: one of 12 hues, 30 degrees apart, in a light or a dark tone. A hash of the task ID picks one of
/// the 24 entries, the same rule as tt-desktop, so a task has one color on every client.
public struct TaskColor: Hashable, Sendable {
    public enum Tone: Sendable {
        case light, dark
    }

    static let hueNames = [
        "red", "orange", "yellow", "lime", "green", "mint", "cyan", "azure", "blue", "violet", "magenta", "rose",
    ]
    static let count = hueNames.count * 2

    /// The hue step, 0 to 11.
    public let hueStep: Int
    public let tone: Tone

    init(index: Int) {
        hueStep = index % Self.hueNames.count
        tone = index < Self.hueNames.count ? .light : .dark
    }

    public static func forTaskID(_ taskID: String) -> TaskColor {
        // Swift's Hasher uses a random seed. FNV-1a keeps colors stable on every device.
        var hash: UInt64 = 14_695_981_039_346_656_037
        for byte in taskID.utf8 {
            hash = (hash ^ UInt64(byte)) &* 1_099_511_628_211
        }
        return TaskColor(index: Int(hash % UInt64(count)))
    }

    /// The hue as a fraction of the color wheel, from 0 up to 1.
    public var hue: Double { Double(hueStep) / Double(Self.hueNames.count) }
    public var saturation: Double { tone == .light ? 0.70 : 0.90 }
    public var brightness: Double { tone == .light ? 0.92 : 0.62 }

    /// A spoken name, such as "dark mint".
    public var name: String { "\(tone) \(Self.hueNames[hueStep])" }
}

public struct TaskIndicator: Equatable, Sendable {
    public let taskID: String?
    public let isRunning: Bool
    public var color: TaskColor? { taskID.map(TaskColor.forTaskID) }

    public init(taskID: String?, isRunning: Bool, isStale: Bool = false) {
        self.taskID = taskID
        self.isRunning = isRunning && !isStale
    }
}
