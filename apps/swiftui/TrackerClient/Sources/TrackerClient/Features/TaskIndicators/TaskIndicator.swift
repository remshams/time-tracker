import Foundation

/// A task's color: one of 12 hues, 30 degrees apart, in a pale or a deep tone. A hash of the task ID picks one of
/// the 24 entries, the same rule as tt-desktop, so a task has one color on every client.
///
/// The color isn't stored, because that would need a migration and a protocol change for something cosmetic. Colors by
/// task order would change whenever a task is added or archived. The rule isn't in the Rust core, because views ask for a
/// color per row on every redraw; both apps check their copies against the same test values.
nonisolated public struct TaskColor: Hashable, Sendable {
    enum Tone: Sendable {
        case pale, deep
    }

    /// An sRGB color with channels from 0 to 1.
    public struct RGB: Equatable, Sendable {
        public let red: Double
        public let green: Double
        public let blue: Double
    }

    static let hueNames = [
        "red", "orange", "yellow", "lime", "green", "mint", "cyan", "azure", "blue", "violet", "magenta", "pink",
    ]
    static let count = hueNames.count * 2

    /// The hue step, 0 to 11.
    let hueStep: Int
    let tone: Tone

    init(index: Int) {
        hueStep = index % Self.hueNames.count
        tone = index < Self.hueNames.count ? .pale : .deep
    }

    public static func forTaskID(_ taskID: String) -> TaskColor {
        // Swift's Hasher uses a random seed. FNV-1a keeps colors stable on every device.
        var hash: UInt64 = 14_695_981_039_346_656_037
        for byte in taskID.utf8 {
            hash = (hash ^ UInt64(byte)) &* 1_099_511_628_211
        }
        return TaskColor(index: Int(hash % UInt64(count)))
    }

    /// A spoken name, such as "deep mint".
    public var name: String { "\(tone) \(Self.hueNames[hueStep])" }

    /// The color for a dark or a light appearance. Every entry has the same OKLCH chroma, and each tone the same
    /// lightness, so no hue reads darker than another. A dark appearance gets lighter colors.
    public func rgb(darkAppearance: Bool) -> RGB {
        let lightness =
            switch (darkAppearance, tone) {
            case (true, .pale): 0.82
            case (true, .deep): 0.68
            case (false, .pale): 0.64
            case (false, .deep): 0.50
            }
        return Self.oklch(lightness: lightness, chroma: 0.14, hueDegrees: 25 + 30 * Double(hueStep))
    }

    /// Converts OKLCH to sRGB with Björn Ottosson's Oklab matrices and clamps colors outside the sRGB gamut.
    static func oklch(lightness: Double, chroma: Double, hueDegrees: Double) -> RGB {
        let hue = hueDegrees * .pi / 180
        let labA = chroma * cos(hue)
        let labB = chroma * sin(hue)
        let long = pow(lightness + 0.396_337_777_4 * labA + 0.215_803_757_3 * labB, 3)
        let medium = pow(lightness - 0.105_561_345_8 * labA - 0.063_854_172_8 * labB, 3)
        let short = pow(lightness - 0.089_484_177_5 * labA - 1.291_485_548_0 * labB, 3)
        return RGB(
            red: encoded(4.076_741_662_1 * long - 3.307_711_591_3 * medium + 0.230_969_929_2 * short),
            green: encoded(-1.268_438_004_6 * long + 2.609_757_401_1 * medium - 0.341_319_396_5 * short),
            blue: encoded(-0.004_196_086_3 * long - 0.703_418_614_7 * medium + 1.707_614_701_0 * short))
    }

    /// The sRGB transfer function, clamped to 0...1.
    static func encoded(_ linear: Double) -> Double {
        let value = linear <= 0.003_130_8 ? 12.92 * linear : 1.055 * pow(linear, 1 / 2.4) - 0.055
        return min(1, max(0, value))
    }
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
