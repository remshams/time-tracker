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

    /// A segment's column among the segments it overlaps. Worklogs of different tasks may overlap (ADR 0052), so the
    /// overlapping ones share the width side by side instead of covering each other.
    public struct Lane: Equatable, Sendable {
        /// The segment's column, 0 for the leftmost.
        public let index: Int
        /// How many columns its group of overlapping segments needs.
        public let count: Int

        /// The lane of a segment that overlaps no other: the whole width.
        public static let fullWidth = Lane(index: 0, count: 1)
    }

    /// Untracked time this long folds, keeping `foldMargin` hours of it to scale on each side.
    static let foldedGapHours = 3.0
    static let foldMargin = 0.5
    /// Blocks that overlap by less than this many points don't share the width. A block exactly the minimum height
    /// otherwise reaches a rounding error into the next one.
    static let laneTolerance = 0.5

    public let parts: [Part]
    /// The gaps drawn to scale with their length. The folded gaps show in their band instead.
    public let gaps: [DayOverviewGap]
    /// The day's segments, earliest first.
    let segments: [DayOverviewSegment]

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
        segments = day.segments
    }

    /// The hours drawn to scale, without the folded ones.
    var drawnHours: Double {
        parts.reduce(0) { sum, part in
            guard case .hours(let from, let to) = part else { return sum }
            return sum + to - from
        }
    }

    var foldCount: Int {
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

    /// How far down the timeline the latest worklog ends, from 0 at the top to 1 at the bottom. Today opens scrolled
    /// there, because the axis runs on to the end of the working day and the hours after the worklog are still empty. A
    /// day without worklogs gives 1.
    public func latestEndFraction(hourHeight: Double, foldHeight: Double) -> Double {
        guard let latestEnd = segments.map(\.endHour).max() else { return 1 }
        return offset(ofHour: latestEnd, hourHeight: hourHeight, foldHeight: foldHeight)
            / height(hourHeight: hourHeight, foldHeight: foldHeight)
    }

    /// Where a scroll view of `visibleHeight` points opens a past day, as its anchor from 0 at the top to 1 at the
    /// bottom. With `padding` points above and below the timeline, the earliest worklog starts `padding` points below the
    /// visible part's top, or as close to that as the timeline's end allows. A day that fits, or one without worklogs,
    /// gives 0.
    public func earliestStartAnchor(
        hourHeight: Double, foldHeight: Double, padding: Double, visibleHeight: Double
    ) -> Double {
        let hidden = height(hourHeight: hourHeight, foldHeight: foldHeight) + 2 * padding - visibleHeight
        guard hidden > 0, let earliestStart = segments.map(\.startHour).min() else { return 0 }
        return min(1, offset(ofHour: earliestStart, hourHeight: hourHeight, foldHeight: foldHeight) / hidden)
    }

    /// The hour height that fills `available` points, between `minimum` and `maximum` and rounded down to whole
    /// points, so a short day fills the window and a long one stays readable and scrolls.
    public func fittedHourHeight(available: Double, foldHeight: Double, minimum: Double, maximum: Double) -> Double {
        let fitted = (available - Double(foldCount) * foldHeight) / max(1, drawnHours)
        return min(maximum, max(minimum, fitted.rounded(.down)))
    }

    /// Each segment's lane by its key, for blocks drawn with `hourHeight` points per hour, `foldHeight` points per band
    /// and at least `minimumHeight` points tall. A short block drawn taller than its time counts as overlapping the
    /// next one, so the next one doesn't cover it.
    ///
    /// Each segment, highest on the timeline first, takes the leftmost column that is free at its top. That order can
    /// differ from the segments' order when the clock goes back an hour at the end of daylight saving time. Segments that overlap, directly
    /// or through others, form a group whose segments all get the group's column count.
    public func lanes(hourHeight: Double, foldHeight: Double, minimumHeight: Double) -> [String: Lane] {
        var lanes: [String: Lane] = [:]
        var group: [(key: String, index: Int)] = []
        var columnBottoms: [Double] = []
        var groupBottom = -Double.infinity
        func closeGroup() {
            for member in group { lanes[member.key] = Lane(index: member.index, count: columnBottoms.count) }
            group = []
            columnBottoms = []
        }
        let drawnOrder = segments.enumerated().sorted {
            ($0.element.startHour, $0.offset) < ($1.element.startHour, $1.offset)
        }
        for (_, segment) in drawnOrder {
            let top = offset(ofHour: segment.startHour, hourHeight: hourHeight, foldHeight: foldHeight)
            let bottom = max(
                offset(ofHour: segment.endHour, hourHeight: hourHeight, foldHeight: foldHeight), top + minimumHeight)
            if top + Self.laneTolerance >= groupBottom { closeGroup() }
            let index = columnBottoms.firstIndex { $0 <= top + Self.laneTolerance } ?? columnBottoms.count
            if index == columnBottoms.count {
                columnBottoms.append(bottom)
            } else {
                columnBottoms[index] = bottom
            }
            group.append((segment.key, index))
            groupBottom = max(groupBottom, bottom)
        }
        closeGroup()
        return lanes
    }

    private static func height(of part: Part, hourHeight: Double, foldHeight: Double) -> Double {
        switch part {
        case .hours(let from, let to): (to - from) * hourHeight
        case .fold: foldHeight
        }
    }
}
