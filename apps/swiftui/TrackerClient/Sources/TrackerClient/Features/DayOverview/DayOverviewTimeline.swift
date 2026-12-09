import Foundation

/// How the main window lays out one day of the overview on a vertical hour axis.
///
/// The Rust core fits the axis around the day's worklogs (ADR 0049). The hours before and after it fold into short
/// bands, and so does untracked time of `foldedGapHours` or more, such as the night between a worklog that crossed
/// midnight and the next morning. The other gaps keep their scale. The timeline only places what the core measured.
public struct DayOverviewTimeline: Equatable, Sendable {
    /// One stretch of the axis, from the top of the day to its bottom.
    public enum Part: Equatable, Sendable {
        /// Hours drawn to scale, in wall-clock hours from 0 to 24.
        case hours(from: Double, to: Double)
        /// Hours folded into a band of fixed height. `untrackedSeconds` is the gap the band stands for, or `nil` for
        /// the quiet hours outside the axis.
        case fold(from: Double, to: Double, untrackedSeconds: Int?)
    }

    /// Untracked time this long folds, keeping `foldMargin` hours of it to scale on each side.
    static let foldedGapHours = 3.0
    static let foldMargin = 0.5

    public let parts: [Part]
    /// The gaps drawn to scale with their length. The folded gaps show in their band instead.
    public let gaps: [DayOverviewGap]

    public init(day: DayOverviewDay) {
        let start = Double(day.axis.startHour)
        let end = Double(day.axis.endHour)
        var parts: [Part] = start > 0 ? [.fold(from: 0, to: start, untrackedSeconds: nil)] : []
        var cursor = start
        var gaps: [DayOverviewGap] = []
        for gap in day.gaps {
            guard gap.endHour - gap.startHour >= Self.foldedGapHours else {
                gaps.append(gap)
                continue
            }
            let from = gap.startHour + Self.foldMargin
            let to = gap.endHour - Self.foldMargin
            parts.append(.hours(from: cursor, to: from))
            parts.append(.fold(from: from, to: to, untrackedSeconds: gap.seconds))
            cursor = to
        }
        parts.append(.hours(from: cursor, to: end))
        if end < 24 { parts.append(.fold(from: end, to: 24, untrackedSeconds: nil)) }
        self.parts = parts
        self.gaps = gaps
    }

    /// The hours drawn to scale, without the folded ones.
    public var drawnHours: Double {
        parts.reduce(0) { sum, part in
            guard case .hours(let from, let to) = part else { return sum }
            return sum + to - from
        }
    }

    public var foldCount: Int {
        parts.count { if case .fold = $0 { true } else { false } }
    }

    /// The whole hours inside the stretches drawn to scale, which get a hairline and a label.
    public var labeledHours: [Int] {
        parts.flatMap { part -> [Int] in
            guard case .hours(let from, let to) = part else { return [] }
            let first = Int(from.rounded(.up))
            let last = Int(to.rounded(.down))
            return first <= last ? Array(first...last) : []
        }
    }

    /// The timeline's height with `hourHeight` points per hour and `foldHeight` points per band.
    public func height(hourHeight: Double, foldHeight: Double) -> Double {
        parts.reduce(0) { $0 + Self.height(of: $1, hourHeight: hourHeight, foldHeight: foldHeight) }
    }

    /// The distance from the top of the timeline to the top of the part at `index`.
    public func top(ofPart index: Int, hourHeight: Double, foldHeight: Double) -> Double {
        parts.prefix(index).reduce(0) { $0 + Self.height(of: $1, hourHeight: hourHeight, foldHeight: foldHeight) }
    }

    /// The distance from the top of the timeline to the wall-clock hour `hour`. An hour inside a band sits in it in
    /// proportion; an hour past the end sits at the bottom.
    public func offset(ofHour hour: Double, hourHeight: Double, foldHeight: Double) -> Double {
        var offset = 0.0
        for part in parts {
            switch part {
            case .hours(let from, let to) where hour <= to:
                return offset + max(0, hour - from) * hourHeight
            case .fold(let from, let to, _) where hour <= to:
                return offset + max(0, hour - from) / (to - from) * foldHeight
            default:
                offset += Self.height(of: part, hourHeight: hourHeight, foldHeight: foldHeight)
            }
        }
        return offset
    }

    /// The hour height that fills `available` points, between `minimum` and `maximum` and rounded down to whole
    /// points, so a short day fills the window and a long one stays readable and scrolls.
    public func fittedHourHeight(available: Double, foldHeight: Double, minimum: Double, maximum: Double) -> Double {
        let fitted = (available - Double(foldCount) * foldHeight) / max(1, drawnHours)
        return min(maximum, max(minimum, fitted.rounded(.down)))
    }

    private static func height(of part: Part, hourHeight: Double, foldHeight: Double) -> Double {
        switch part {
        case .hours(let from, let to): (to - from) * hourHeight
        case .fold: foldHeight
        }
    }
}
