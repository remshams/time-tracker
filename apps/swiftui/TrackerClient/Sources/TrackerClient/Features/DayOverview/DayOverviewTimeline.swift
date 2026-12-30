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

    /// The column of a segment, a gap's mark or a band's label among those it overlaps. Worklogs of different tasks may
    /// overlap (ADR 0052), so the overlapping ones share the width side by side instead of covering each other.
    public struct Lane: Equatable, Sendable {
        /// The column, 0 for the leftmost.
        public let index: Int
        /// How many columns its overlapping group needs.
        public let count: Int

        /// The lane of what overlaps nothing: the whole width.
        public static let fullWidth = Lane(index: 0, count: 1)
    }

    /// Where a gap's mark sits, in points from the top of the timeline.
    public struct GapMark: Equatable, Identifiable, Sendable {
        public let gap: DayOverviewGap
        public let top: Double
        public let height: Double
        public let lane: Lane

        public var id: String { gap.id }
    }

    /// How the blocks, the gaps' marks and the bands' labels share the timeline.
    public struct Placement: Equatable, Sendable {
        /// Each segment's lane by its key.
        public let lanes: [String: Lane]
        public let gaps: [GapMark]
        /// The lane of each band's label by the band's index in `parts`.
        public let foldLabels: [Int: Lane]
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
    /// bottom. With `padding` points above and below the timeline, the earliest worklog starts `padding` points below
    /// the visible part's top, or as close to that as the timeline's end allows. A day that fits, or one without
    /// worklogs, gives 0.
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

    /// Places the blocks, the gaps' marks and the bands' labels, for blocks drawn with `hourHeight` points per hour,
    /// `foldHeight` points per band and at least `minimumBlock` points tall. A short block drawn taller than its time
    /// counts as overlapping the next one, so the next one doesn't cover it.
    ///
    /// Such a block also reaches into the gap after it, whose mark then starts below the block. When that leaves less
    /// than the `labeledGap` points a mark needs to show its length, the mark takes a lane next to the block instead. A
    /// gap too low for its length keeps its whole mark, partly behind the block.
    ///
    /// A band's label sits in the band's middle and also needs `labeledGap` points. It takes a lane next to a short
    /// block that reaches that far into the band.
    public func placement(
        hourHeight: Double, foldHeight: Double, minimumBlock: Double, labeledGap: Double
    ) -> Placement {
        let y = { (hour: Double) in offset(ofHour: hour, hourHeight: hourHeight, foldHeight: foldHeight) }
        let blocks = segments.map { segment in
            let top = y(segment.startHour)
            return Span(top: top, bottom: max(y(segment.endHour), top + minimumBlock))
        }
        let marks = gaps.map { gap in
            let whole = Span(top: y(gap.startHour), bottom: y(gap.endHour))
            let below = Span(
                top: blocks.filter { $0.top < whole.top }.map(\.bottom).reduce(whole.top, max), bottom: whole.bottom)
            let hasRoomBelow = below.height >= labeledGap
            return (
                gap: gap, span: hasRoomBelow ? below : whole, needsLane: !hasRoomBelow && whole.height >= labeledGap
            )
        }
        let labels = parts.enumerated().compactMap { index, part -> (part: Int, span: Span)? in
            guard case .fold(let from, _, _) = part else { return nil }
            let top = y(from) + (foldHeight - labeledGap) / 2
            return (index, Span(top: top, bottom: top + labeledGap))
        }
        let lanes = Self.lanes(of: blocks + marks.filter(\.needsLane).map(\.span) + labels.map(\.span))
        var markLanes = lanes.dropFirst(blocks.count)
        return Placement(
            lanes: Dictionary(uniqueKeysWithValues: zip(segments.map(\.key), lanes)),
            gaps: marks.map { mark in
                GapMark(
                    gap: mark.gap, top: mark.span.top, height: mark.span.height,
                    lane: mark.needsLane ? markLanes.removeFirst() : .fullWidth)
            },
            foldLabels: Dictionary(uniqueKeysWithValues: zip(labels.map(\.part), lanes.suffix(labels.count))))
    }

    /// A stretch of the timeline in points from its top.
    private struct Span {
        let top: Double
        let bottom: Double
        var height: Double { bottom - top }
    }

    /// The lane of each span, in the order of `spans`.
    ///
    /// Each span, highest on the timeline first, takes the leftmost column that is free at its top. That order can
    /// differ from the segments' order when the clock goes back an hour at the end of daylight saving time. Spans that
    /// overlap, directly or through others, form a group whose spans all get the group's column count.
    private static func lanes(of spans: [Span]) -> [Lane] {
        var lanes = Array(repeating: Lane.fullWidth, count: spans.count)
        var group: [(span: Int, column: Int)] = []
        var columnBottoms: [Double] = []
        var groupBottom = -Double.infinity
        func closeGroup() {
            for member in group { lanes[member.span] = Lane(index: member.column, count: columnBottoms.count) }
            group = []
            columnBottoms = []
        }
        for (index, span) in spans.enumerated().sorted(by: { ($0.element.top, $0.offset) < ($1.element.top, $1.offset) }
        ) {
            if span.top + laneTolerance >= groupBottom { closeGroup() }
            let column = columnBottoms.firstIndex { $0 <= span.top + laneTolerance } ?? columnBottoms.count
            if column == columnBottoms.count {
                columnBottoms.append(span.bottom)
            } else {
                columnBottoms[column] = span.bottom
            }
            group.append((index, column))
            groupBottom = max(groupBottom, span.bottom)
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
