import Foundation

/// The hours that every bar spans, so that bars line up from one day to the next, with the hairlines and labels the
/// window draws on it.
///
/// The history takes its axis from the Rust core's worklog days (ADR 0049). The worklog dialogs fit their own axis
/// around one worklog with the same rule, which the core doesn't export yet: it fits the spans, rounded out to whole
/// hours, and is at least `minimumSpan` hours wide. Without spans it shows 9 to 17.
public struct WorklogHourAxis: Equatable, Sendable {
    static let minimumSpan = 8
    /// About the widest character of a label in its small font, in points, so "10am" takes 28.
    private static let characterWidth = 7.0
    /// The least distance between two labels, in points.
    private static let labelGap = 4.0

    public let startHour: Int
    public let endHour: Int

    init(startHour: Int, endHour: Int) {
        self.startHour = startHour
        self.endHour = endHour
    }

    /// An axis that fits every span, for a dialog that shows one worklog. Passing the span the dialog opened with
    /// next to the edited one keeps the scale still, so an edit moves the bar instead.
    public init(covering spans: [WorklogSpan]) {
        var low = 9
        var high = 17
        if let first = spans.map(\.startHour).min(), let last = spans.map(\.endHour).max() {
            low = Int(first.rounded(.down))
            high = max(low, Int(last.rounded(.up)))
        }
        // Widen both ways, the start by the larger half, then give what midnight blocks on one side to the other.
        let missing = max(0, Self.minimumSpan - (high - low))
        let earlier = min(low, (missing + 1) / 2)
        high = min(24, high + missing - earlier)
        low = min(low - earlier, high - Self.minimumSpan)
        self.init(startHour: low, endHour: high)
    }

    /// Where `hours` sits on the axis, from 0 at its start to 1 at its end.
    public func position(_ hours: Double) -> Double {
        min(1, max(0, (hours - Double(startHour)) / Double(endHour - startHour)))
    }

    /// The hours between the ends that get a hairline: every second hour on a short axis, every third or fourth on a
    /// longer one.
    public var gridHours: [Int] {
        (startHour + 1..<endHour).filter { $0 % step == 0 }
    }

    /// The hours that get a label on an axis of `width` points: both ends, whose labels stay inside the axis, and the
    /// hairlines at least a step away from them. A hairline's label is centered on it, and left out if it would come
    /// too close to the label before it or to the last one.
    public func labeledHours(in width: Double, locale: Locale = .autoupdatingCurrent) -> [Int] {
        let labelWidth = { Double(Self.label($0, locale: locale).count) * Self.characterWidth }
        let lastLabelStart = width - labelWidth(endHour)
        var hours = [startHour]
        var previousLabelEnd = labelWidth(startHour)
        for hour in gridHours where hour - startHour >= step && endHour - hour >= step {
            let start = width * position(Double(hour)) - labelWidth(hour) / 2
            let end = start + labelWidth(hour)
            if start - previousLabelEnd >= Self.labelGap && lastLabelStart - end >= Self.labelGap {
                hours.append(hour)
                previousLabelEnd = end
            }
        }
        return hours + [endHour]
    }

    private var step: Int {
        let span = endHour - startHour
        return span <= 10 ? 2 : span <= 15 ? 3 : 4
    }

    /// An hour's label: "9" and "17" on a 24-hour clock, "9am" and "5pm" on a 12-hour one. Midnight at the end of the
    /// day is "24" or "12am".
    public static func label(_ hour: Int, locale: Locale = .autoupdatingCurrent) -> String {
        let pattern = DateFormatter.dateFormat(fromTemplate: "j", options: 0, locale: locale) ?? ""
        guard pattern.contains("a") else { return String(hour) }
        let clock = hour % 12 == 0 ? 12 : hour % 12
        return "\(clock)\(hour % 24 < 12 ? "am" : "pm")"
    }
}
