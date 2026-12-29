import Foundation

/// The widths of a bar's segments, the gap between them and the wider one between projects, in points.
///
/// Each segment is as wide as its share, but at least `minimum`, so a task with a few seconds stays visible and
/// clickable. Raising a share to the minimum takes width from the wider ones. When the minimum widths and gaps don't
/// fit, all gaps go and the minimum shrinks, so every segment stays inside the bar.
public struct DailyTotalsBarLayout: Equatable, Sendable {
    public let gap: Double
    public let groupGap: Double
    /// One width per share, grouped and ordered like the shares.
    public let widths: [[Double]]

    /// `groups` holds the fractions of each project's shares. No group is empty, unless there are no shares at
    /// all.
    public init(groups: [[Double]], width: Double, gap: Double, groupGap: Double, minimum: Double) {
        let fractions = groups.flatMap(\.self)
        guard !fractions.isEmpty else {
            self.gap = gap
            self.groupGap = groupGap
            widths = []
            return
        }
        let count = Double(fractions.count)
        let gaps = gap * Double(fractions.count - groups.count) + groupGap * Double(groups.count - 1)
        let crowded = count * minimum + gaps > width
        self.gap = crowded ? 0 : gap
        self.groupGap = crowded ? 0 : groupGap
        let minimum = min(minimum, max(0, width) / count)
        let usable = max(0, width - (crowded ? 0 : gaps))
        // Each pass that finds a share below the minimum adds at least one, so one pass per share and a last one to
        // confirm are enough.
        var narrow = Set<Int>()
        for _ in 0...fractions.count {
            let tooNarrow = Self.wide(fractions, narrow: narrow, usable: usable, minimum: minimum).filter {
                $0.width < minimum
            }
            if tooNarrow.isEmpty { break }
            narrow.formUnion(tooNarrow.map(\.index))
        }
        let wide = Dictionary(
            uniqueKeysWithValues: Self.wide(fractions, narrow: narrow, usable: usable, minimum: minimum).map {
                ($0.index, $0.width)
            })
        var remaining = fractions.indices.map { wide[$0] ?? minimum }[...]
        widths = groups.map { group in
            defer { remaining = remaining.dropFirst(group.count) }
            return Array(remaining.prefix(group.count))
        }
    }

    /// The widths of the shares outside `narrow`, which split what the narrow ones leave by their fractions.
    private static func wide(
        _ fractions: [Double], narrow: Set<Int>, usable: Double, minimum: Double
    ) -> [(index: Int, width: Double)] {
        let rest = max(0, usable - minimum * Double(narrow.count))
        let wide = fractions.indices.filter { !narrow.contains($0) }
        let sum = wide.reduce(0) { $0 + fractions[$1] }
        return wide.map { ($0, sum == 0 ? 0 : rest * fractions[$0] / sum) }
    }
}
