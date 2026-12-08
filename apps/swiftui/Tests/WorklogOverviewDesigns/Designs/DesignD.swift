import SwiftUI
import TrackerClient

// Design D: the Day Arch. A day is a rainbow that spans only the hours the user worked. Worklogs are bands in their
// task color, the hours stand under the band, and gaps are dotted with their length. Every worklog's task name and
// duration sit outside the arch, level, on a short leader line. Long idle stretches, such as the night before an
// overnight worklog, fold into a short break, so the arch never spends its width on sleep. The bowl under the arch
// holds the day's total and the running task, or the selected worklog's actions.
//
// Its main home is the main window: clicking "Today" at the top of the sidebar shows the arch as the detail. A
// floating glass panel shows the same arch over any app for a quick glance (a global shortcut, like Quick Track), and
// a small arch heads the menu bar menu. A row of small arches on one shared hour range flips back through seven days.

let designScenarios: [DesignScenario] = [
    DesignScenario(name: "d-today", select: nil) { context in
        AnyView(DayArchWindow(runtime: context.runtime, day: OverviewFixture.days[0]))
    },
    DesignScenario(name: "d-thursday", select: nil) { context in
        AnyView(DayArchWindow(runtime: context.runtime, day: OverviewFixture.days[1]))
    },
    DesignScenario(name: "d-action", select: nil) { context in
        AnyView(
            DayArchWindow(
                runtime: context.runtime, day: OverviewFixture.days[0], selected: OverviewFixture.days[0].entries[4]))
    },
    DesignScenario(name: "d-panel", chrome: .panel) { _ in
        AnyView(DayArchPanel(day: OverviewFixture.days[0]))
    },
    DesignScenario(name: "d-menubar", chrome: .panel) { _ in
        AnyView(MenuBarArch(day: OverviewFixture.days[0]))
    },
]

// MARK: - Layout

nonisolated private enum ArchLayout {
    static let panelWidth: CGFloat = 760
    static let archWidth: CGFloat = 720
    static let band: CGFloat = 34
    static let menuWidth: CGFloat = 300
    static let menuArch: CGFloat = 268
    static let menuBand: CGFloat = 18
    static let miniArch: CGFloat = 72
    static let miniBand: CGFloat = 7
    /// The arch covers this many degrees, centered on the top.
    static let sweep: Double = 140
    /// Idle stretches longer than this fold into a break.
    static let foldAfter: Double = 3
    /// How many hours of width a folded break takes.
    static let breakWeight: Double = 0.8
    /// Gaps shorter than this aren't marked.
    static let minimumGap: Double = 10.0 / 60
    /// The angle left open between two worklogs that touch, in degrees.
    static let seam: Double = 0.5
    static let selectedLift: CGFloat = 6
    static let handle: CGFloat = 13
    /// Room above the arch and beside it for the names, and under it for the bowl's content.
    static let outerRoom: CGFloat = 64
    static let sideRoom: CGFloat = 130
    static let bowlRoom: CGFloat = 40
    static let shareBar: CGFloat = 10
    static let track = 0.07
    /// White stripes over a running worklog's band.
    static let runningStripes = 0.3
    /// Below this many points per hour the hour labels show every second hour.
    static let denseHours: CGFloat = 36
    /// Estimates of a caption character's width and a label's height, to place the names without overlaps.
    static let characterWidth: CGFloat = 7
    static let labelHeight: CGFloat = 16
    /// How far a name moves out from the band each time it would overlap another.
    static let labelStep: CGFloat = 18
    static let maximumLabel: CGFloat = 190
    static let minimumLabel: CGFloat = 96
    /// Labels whose band points more sideways than this (the cosine of its angle) sit beside the arch.
    static let besideTheArch: CGFloat = 0.7
    static let leaderGap: CGFloat = 3
    static let leaderLength: CGFloat = 12
}

private let calendar = OverviewFixture.calendar
private let now = OverviewFixture.now

// MARK: - Formatting

private func format(_ date: Date, _ template: String) -> String {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_GB")
    formatter.timeZone = calendar.timeZone
    formatter.dateFormat = template
    return formatter.string(from: date)
}

private func clock(_ date: Date) -> String { format(date, "H:mm") }

private func hm(_ interval: TimeInterval) -> String {
    let minutes = Int(interval / 60)
    return "\(minutes / 60):" + String(format: "%02d", minutes % 60)
}

private func short(_ hours: Double) -> String {
    let minutes = Int((hours * 60).rounded())
    if minutes < 60 { return "\(minutes)m" }
    return minutes % 60 == 0 ? "\(minutes / 60)h" : "\(minutes / 60)h \(minutes % 60)m"
}

// MARK: - Day data

private struct ArchSlice: Identifiable {
    let entry: OverviewEntry
    let from: Double
    let to: Double
    let fromPreviousDay: Bool
    var id: String { entry.id }
}

private extension OverviewDay {
    func hour(_ moment: Date) -> Double { min(24, max(0, moment.timeIntervalSince(date) / 3600)) }

    var slices: [ArchSlice] {
        entries.map { entry in
            ArchSlice(
                entry: entry, from: hour(entry.start), to: hour(entry.end ?? now), fromPreviousDay: entry.start < date)
        }
        .sorted { $0.from < $1.from }
    }

    /// Gaps between worklogs that are too short to fold.
    var gaps: [(from: Double, to: Double)] {
        let ordered = slices
        return zip(ordered, ordered.dropFirst()).compactMap { earlier, later in
            let length = later.from - earlier.to
            return length >= ArchLayout.minimumGap && length < ArchLayout.foldAfter ? (earlier.to, later.from) : nil
        }
    }

    var running: OverviewEntry? { entries.first { $0.isRunning } }

    var title: String {
        if isToday { return "Today" }
        if calendar.isDate(date, inSameDayAs: calendar.date(byAdding: .day, value: -1, to: now)!) { return "Yesterday" }
        return format(date, "EEEE")
    }
}

// MARK: - The arch's geometry

/// Maps wall-clock hours onto the arch. The arch shows whole hours around each cluster of worklogs; the folded idle
/// time between clusters takes a fixed short width.
private struct ArchAxis {
    /// The shown hour ranges, oldest first.
    let segments: [ClosedRange<Double>]

    init(slices: [ArchSlice]) {
        var clusters: [ClosedRange<Double>] = []
        for slice in slices.sorted(by: { $0.from < $1.from }) {
            if let last = clusters.last, slice.from - last.upperBound < ArchLayout.foldAfter {
                clusters[clusters.count - 1] = last.lowerBound...max(last.upperBound, slice.to)
            } else {
                clusters.append(slice.from...slice.to)
            }
        }
        if clusters.isEmpty { clusters = [9...17] }
        segments = clusters.map { floor($0.lowerBound)...max(floor($0.lowerBound) + 1, ceil($0.upperBound)) }
    }

    /// One range for the week row, so its small arches compare hour by hour.
    static let shared = ArchAxis(slices: OverviewFixture.days.flatMap(\.slices))

    private var weight: Double {
        segments.reduce(0) { $0 + $1.upperBound - $1.lowerBound }
            + Double(segments.count - 1) * ArchLayout.breakWeight
    }

    /// Where an hour sits along the arch, from 0 at the left end to 1 at the right.
    func fraction(_ hour: Double) -> Double {
        var offset = 0.0
        for segment in segments {
            if hour <= segment.upperBound {
                return (offset + max(0, hour - segment.lowerBound)) / weight
            }
            offset += segment.upperBound - segment.lowerBound + ArchLayout.breakWeight
        }
        return 1
    }

    /// The screen angle of an hour: the arch runs clockwise over the top.
    func degrees(_ hour: Double) -> Double { -90 - ArchLayout.sweep / 2 + fraction(hour) * ArchLayout.sweep }

    func pointsPerHour(radius: CGFloat) -> CGFloat {
        CGFloat(ArchLayout.sweep / weight / 180 * .pi) * radius
    }

    /// The folded stretches between segments, as their real start and end hours.
    var breaks: [(from: Double, to: Double)] {
        zip(segments, segments.dropFirst()).map { ($0.upperBound, $1.lowerBound) }
    }
}

/// The arch's size: its center below the top edge and its radius at the middle of the band.
private struct ArchFrame {
    let width: CGFloat
    let band: CGFloat
    let outer: CGFloat
    let side: CGFloat
    let bowl: CGFloat

    private var halfSweep: Double { ArchLayout.sweep / 2 / 180 * .pi }

    var radius: CGFloat { (width / 2 - side - band / 2) / CGFloat(sin(halfSweep)) }
    var center: CGPoint { CGPoint(x: width / 2, y: outer + band / 2 + radius) }
    var height: CGFloat { center.y - radius * CGFloat(cos(halfSweep)) + band / 2 + bowl }

    func point(_ degrees: Double, _ radius: CGFloat) -> CGPoint {
        let radians = degrees / 180 * .pi
        return CGPoint(x: center.x + radius * CGFloat(cos(radians)), y: center.y + radius * CGFloat(sin(radians)))
    }
}

/// A piece of the band between two angles.
nonisolated private struct BandArc: Shape {
    let center: CGPoint
    let radius: CGFloat
    let from: Double
    let to: Double

    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.addArc(
            center: center, radius: radius, startAngle: .degrees(from), endAngle: .degrees(to), clockwise: false)
        return path
    }
}

// MARK: - The arch

/// How much an arch shows: the full arch with names, the menu's arch with hours only, or a small arch with bands only.
private enum ArchDetail {
    case full
    case hours
    case bands
}

private struct DayArch: View {
    let day: OverviewDay
    let width: CGFloat
    let band: CGFloat
    var selected: OverviewEntry?
    var detail = ArchDetail.full
    /// The week row passes the shared axis; otherwise the arch fits the day.
    var sharedAxis: ArchAxis?

    private var axis: ArchAxis { sharedAxis ?? ArchAxis(slices: day.slices) }
    private var frame: ArchFrame {
        switch detail {
        case .full:
            ArchFrame(
                width: width, band: band, outer: ArchLayout.outerRoom, side: ArchLayout.sideRoom,
                bowl: ArchLayout.bowlRoom)
        case .hours:
            ArchFrame(width: width, band: band, outer: Spacing.small, side: Spacing.xSmall, bowl: Spacing.xxLarge)
        case .bands:
            ArchFrame(width: width, band: band, outer: 1, side: 1, bowl: 1)
        }
    }

    var body: some View {
        ZStack {
            ForEach(axis.segments, id: \.lowerBound) { segment in
                arc(segment.lowerBound, segment.upperBound)
                    .stroke(Color.primary.opacity(ArchLayout.track), lineWidth: band)
            }
            if detail != .bands {
                hourMarks
                ForEach(day.gaps, id: \.from) { gap in gapMark(gap.from, gap.to) }
            }
            if detail == .full { breakMarks }
            ForEach(day.slices) { slice in worklog(slice) }
            if day.isToday { needle }
            if detail == .full {
                if let selected, let slice = day.slices.first(where: { $0.id == selected.id }) {
                    handles(slice)
                } else {
                    names
                }
            }
        }
        .frame(width: width, height: frame.height)
    }

    private func arc(_ from: Double, _ to: Double) -> BandArc {
        BandArc(center: frame.center, radius: frame.radius, from: axis.degrees(from), to: axis.degrees(to))
    }

    // Hour numbers under the band, every hour where there's room.
    private var hourMarks: some View {
        let step = axis.pointsPerHour(radius: frame.radius) < ArchLayout.denseHours ? 2 : 1
        let hours = axis.segments.flatMap { segment in
            stride(from: Int(segment.lowerBound), through: Int(segment.upperBound), by: step).map { $0 }
        }
        return ForEach(hours, id: \.self) { hour in
            Text(hour == 24 ? "0" : "\(hour)")
                .font(TextRole.duration(.caption))
                .foregroundStyle(.secondary)
                .position(frame.point(axis.degrees(Double(hour)), frame.radius - band / 2 - Spacing.medium))
        }
    }

    private var breakMarks: some View {
        ForEach(axis.breaks, id: \.from) { item in
            let middle = (axis.degrees(item.from) + axis.degrees(item.to)) / 2
            VStack(spacing: 0) {
                Image(systemName: "moon.zzz")
                Text(short(item.to - item.from))
            }
            .font(TextRole.caption)
            .foregroundStyle(.secondary)
            .fixedSize()
            .position(frame.point(middle, frame.radius))
        }
    }

    // A dotted line along the band with the gap's length, level, in the band when it fits.
    private func gapMark(_ from: Double, _ to: Double) -> some View {
        let middle = (axis.degrees(from) + axis.degrees(to)) / 2
        let length = (axis.degrees(to) - axis.degrees(from)) / 180 * .pi * frame.radius
        return ZStack {
            arc(from, to).stroke(
                Color.secondary, style: StrokeStyle(lineWidth: BorderWidth.needle, lineCap: .round, dash: [0.5, 4]))
            if length > 30 && detail == .full {
                Text(short(to - from))
                    .font(TextRole.captionEmphasis)
                    .foregroundStyle(.secondary)
                    .fixedSize()
                    .padding(.horizontal, Spacing.xxSmall)
                    .background(Capsule().fill(Color(nsColor: .windowBackgroundColor)))
                    .position(frame.point(middle, frame.radius))
            }
        }
    }

    @ViewBuilder private func worklog(_ slice: ArchSlice) -> some View {
        let isSelected = slice.id == selected?.id
        let dimmed = selected != nil && !isSelected
        let lift = isSelected ? ArchLayout.selectedLift : 0
        let seam = detail == .bands ? ArchLayout.seam * 2 : ArchLayout.seam
        let start = axis.degrees(slice.from) + (slice.fromPreviousDay ? 0 : seam)
        let end = max(start + seam, axis.degrees(slice.to) - (slice.entry.isRunning ? 0 : seam))
        let shape = BandArc(center: frame.center, radius: frame.radius + lift, from: start, to: end)
        let thickness = isSelected ? band + Spacing.xSmall : band
        ZStack {
            shape.stroke(
                slice.entry.color.opacity(isSelected || slice.entry.isRunning ? 1 : Emphasis.restingBar),
                lineWidth: thickness)
            if slice.entry.isRunning {
                shape.stroke(
                    Color.white.opacity(ArchLayout.runningStripes),
                    style: StrokeStyle(lineWidth: thickness, dash: [2, 5]))
            }
        }
        .opacity(dimmed ? Emphasis.halo : Emphasis.full)
        .shadow(color: isSelected ? .black.opacity(Emphasis.pressedTint) : .clear, radius: Spacing.xSmall, y: 1)
    }

    private var needle: some View {
        let degrees = axis.degrees(day.hour(now))
        let color = day.running?.color ?? .primary
        let inner = frame.radius - band / 2 - (detail == .bands ? 0 : Spacing.xSmall)
        let outer = frame.radius + band / 2 + (detail == .bands ? 1 : Spacing.xSmall)
        return Path { path in
            path.move(to: frame.point(degrees, inner))
            path.addLine(to: frame.point(degrees, outer))
        }
        .stroke(color, style: StrokeStyle(lineWidth: BorderWidth.needle, lineCap: .round))
    }

    // MARK: Names

    private struct NameLabel: Identifiable {
        let slice: ArchSlice
        let anchor: CGPoint
        let edge: CGPoint
        let rect: CGRect
        let alignment: TextAlignment
        var id: String { slice.id }
    }

    /// Every worklog's name and duration outside the arch, level. Each label starts next to its band's middle and
    /// moves outward until it overlaps no earlier label; a leader line joins it to the band.
    private var names: some View {
        ForEach(nameLabels()) { label in
            ZStack {
                Path { path in
                    path.move(to: label.edge)
                    path.addLine(to: label.anchor)
                }
                .stroke(label.slice.entry.color, lineWidth: BorderWidth.hairline)
                nameText(label.slice, width: label.rect.width, alignment: label.alignment)
                    .position(x: label.rect.midX, y: label.rect.midY)
            }
        }
    }

    /// The text after the name: the duration, "running 1:12", or where an overnight worklog began.
    private func detailText(_ slice: ArchSlice) -> String {
        let entry = slice.entry
        if entry.isRunning { return "running \(hm(entry.duration()))" }
        if slice.fromPreviousDay { return "from \(format(entry.start, "EEE")) \(clock(entry.start))" }
        return hm(entry.duration())
    }

    /// A label wraps onto more lines instead of being cut when it's wider than the room it has.
    private func nameText(_ slice: ArchSlice, width: CGFloat, alignment: TextAlignment) -> some View {
        let entry = slice.entry
        let name = Text(entry.taskName).font(TextRole.captionEmphasis)
            .foregroundStyle(entry.isRunning ? entry.color : .primary)
        let detail = Text(detailText(slice)).font(TextRole.duration(.caption))
            .foregroundStyle(entry.isRunning || slice.fromPreviousDay ? AnyShapeStyle(entry.color) : AnyShapeStyle(.secondary))
        return Text("\(name)  \(detail)")
            .multilineTextAlignment(alignment)
            .frame(
                width: width,
                alignment: alignment == .trailing ? .trailing : alignment == .leading ? .leading : .center)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func nameLabels() -> [NameLabel] {
        var placed: [NameLabel] = []
        for slice in day.slices {
            let middle = (axis.degrees(slice.from) + axis.degrees(slice.to)) / 2
            let radians = middle / 180 * .pi
            let direction = CGPoint(x: cos(radians), y: sin(radians))
            let natural = CGFloat(slice.entry.taskName.count + detailText(slice).count + 2) * ArchLayout.characterWidth
            // Labels at the ends of the arch sit beside it, so they get only the room between the arch and the edge.
            let beside = abs(direction.x) > ArchLayout.besideTheArch
            let alignment: TextAlignment = beside ? (direction.x < 0 ? .trailing : .leading) : .center
            let edge = frame.point(middle, frame.radius + band / 2 + ArchLayout.leaderGap)
            var distance = frame.radius + band / 2 + ArchLayout.leaderGap + ArchLayout.leaderLength
            var label: NameLabel?
            for _ in 0..<16 {
                let anchor = frame.point(middle, distance)
                let room = beside ? (direction.x < 0 ? anchor.x : width - anchor.x) : ArchLayout.maximumLabel
                let labelWidth = min(natural, ArchLayout.maximumLabel, max(ArchLayout.minimumLabel, room))
                let lines = (natural / labelWidth).rounded(.up)
                let size = CGSize(width: labelWidth, height: ArchLayout.labelHeight * lines)
                // The label grows away from the arch: to the left on the left half, to the right on the right half.
                // A label beside the arch centers on its leader; one above it sits on the leader's end.
                var x =
                    beside
                    ? (direction.x < 0 ? anchor.x - size.width - ArchLayout.leaderGap : anchor.x + ArchLayout.leaderGap)
                    : anchor.x + direction.x * size.width / 2 - size.width / 2
                x = min(max(0, x), width - size.width)
                let y =
                    beside
                    ? anchor.y - size.height / 2 : anchor.y + direction.y * size.height / 2 - size.height / 2
                let rect = CGRect(x: x, y: y, width: size.width, height: size.height)
                // The leader ends where it meets the label, which the frame's edge may have pushed sideways.
                let touch = CGPoint(
                    x: min(max(anchor.x, rect.minX), rect.maxX), y: min(max(anchor.y, rect.minY), rect.maxY))
                let toEdge = CGPoint(x: edge.x - touch.x, y: edge.y - touch.y)
                let length = max(1, hypot(toEdge.x, toEdge.y))
                let end = CGPoint(
                    x: touch.x + toEdge.x / length * ArchLayout.leaderGap,
                    y: touch.y + toEdge.y / length * ArchLayout.leaderGap)
                label = NameLabel(slice: slice, anchor: end, edge: edge, rect: rect, alignment: alignment)
                let clear =
                    !reachesBand(rect)
                    && !placed.contains(where: { $0.rect.insetBy(dx: -Spacing.xSmall, dy: -1).intersects(rect) })
                if clear { break }
                distance += ArchLayout.labelStep
            }
            if let label { placed.append(label) }
        }
        return placed
    }

    /// Whether a label would touch the band, which happens when the frame's edge pushes it sideways.
    private func reachesBand(_ rect: CGRect) -> Bool {
        let points = [
            CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.minY),
            CGPoint(x: rect.minX, y: rect.maxY), CGPoint(x: rect.maxX, y: rect.maxY),
            CGPoint(x: rect.midX, y: rect.maxY), CGPoint(x: rect.midX, y: rect.minY),
        ]
        let limit = frame.radius + band / 2 + ArchLayout.leaderGap
        return points.contains { hypot($0.x - frame.center.x, $0.y - frame.center.y) < limit }
    }

    /// The selected worklog's ends, which the user drags to correct its times, with the times beside them.
    private func handles(_ slice: ArchSlice) -> some View {
        ForEach([slice.from, slice.to], id: \.self) { hour in
            let time = hour == slice.from ? slice.entry.start : slice.entry.end ?? now
            ZStack {
                Text(clock(time))
                    .font(TextRole.captionEmphasis)
                    .monospacedDigit()
                    .foregroundStyle(slice.entry.color)
                    .fixedSize()
                    .position(
                        frame.point(axis.degrees(hour), frame.radius + band / 2 + ArchLayout.selectedLift + Spacing.large))
                Circle()
                    .fill(Color(nsColor: .windowBackgroundColor))
                    .overlay { Circle().strokeBorder(slice.entry.color, lineWidth: BorderWidth.focus) }
                    .frame(width: ArchLayout.handle, height: ArchLayout.handle)
                    .shadow(color: .black.opacity(Emphasis.halo), radius: 2, y: 1)
                    .position(frame.point(axis.degrees(hour), frame.radius + ArchLayout.selectedLift))
            }
        }
    }
}

// MARK: - The bowl under the arch

/// The day's total and the running task, in the bowl under the arch.
private struct ArchSummary: View {
    let day: OverviewDay
    var compact = false

    var body: some View {
        VStack(spacing: compact ? 0 : Spacing.xSmall) {
            Text(day.isToday ? "Today" : format(day.date, "EEEE d MMM"))
                .font(compact ? TextRole.caption : TextRole.heading)
                .foregroundStyle(.secondary)
            Text(day.entries.isEmpty ? "0:00" : hm(day.total()))
                .font(compact ? TextRole.duration(.title2).weight(.medium) : TextRole.dayTotal)
            if let running = day.running {
                HStack(spacing: Spacing.xSmall) {
                    TaskIndicatorView(taskID: running.taskID, isRunning: true, hasTimeToday: true)
                    Text(running.taskName).lineLimit(1)
                    Text(hm(running.duration())).monospacedDigit().foregroundStyle(running.color)
                }
                .font(TextRole.caption)
                .padding(.horizontal, Spacing.small)
                .padding(.vertical, Spacing.xxSmall)
                .background(Capsule().fill(running.color.opacity(Emphasis.hoverTint)))
            }
        }
    }
}

/// What the bowl shows while a worklog is selected: the worklog and its four actions.
private struct WorklogActions: View {
    let entry: OverviewEntry

    var body: some View {
        VStack(spacing: Spacing.small) {
            HStack(spacing: Spacing.small) {
                TaskIndicatorView(taskID: entry.taskID, isRunning: entry.isRunning, hasTimeToday: true)
                Text(entry.taskName).font(TextRole.heading)
                Text("\(clock(entry.start)) – \(entry.end.map(clock) ?? "now")")
                    .font(TextRole.duration(.body))
                    .foregroundStyle(.secondary)
                Text(hm(entry.duration()))
                    .font(TextRole.duration(.body).weight(.semibold))
                    .foregroundStyle(entry.color)
            }
            HStack(spacing: Spacing.small) {
                Button("Edit times", systemImage: "clock.arrow.circlepath") {}
                Button("Split", systemImage: "scissors") {}
                Button("Move", systemImage: "arrow.right.square") {}
                Button("Delete", systemImage: "trash", role: .destructive) {}
            }
            .controlSize(.small)
            .buttonStyle(.bordered)
            Text("Or drag an end of the band.")
                .font(TextRole.caption)
                .foregroundStyle(.secondary)
        }
    }
}

// MARK: - Task totals

/// Today's split by task, drawn like the sidebar's bar, with the names and totals under it.
private struct TaskShares: View {
    let day: OverviewDay

    var body: some View {
        let totals = day.totalsByTask()
        let sum = max(1, totals.reduce(0) { $0 + $1.duration })
        VStack(alignment: .leading, spacing: Spacing.small) {
            GeometryReader { proxy in
                HStack(spacing: Spacing.xxSmall) {
                    ForEach(totals, id: \.taskID) { total in
                        RoundedRectangle(cornerRadius: CornerRadius.small, style: .continuous)
                            .fill(ColorRole.task(TaskColor.forTaskID(total.taskID)))
                            .frame(
                                width: max(
                                    Spacing.xSmall,
                                    (proxy.size.width - Spacing.xxSmall * CGFloat(totals.count - 1)) * total.duration
                                        / sum))
                    }
                }
            }
            .frame(height: ArchLayout.shareBar)
            LazyVGrid(
                columns: Array(
                    repeating: GridItem(.flexible(), spacing: Spacing.large, alignment: .leading), count: 3),
                alignment: .leading, spacing: Spacing.xSmall
            ) {
                ForEach(totals, id: \.taskID) { total in
                    HStack(spacing: Spacing.small) {
                        TaskIndicatorView(
                            taskID: total.taskID, isRunning: day.running?.taskID == total.taskID, hasTimeToday: true)
                        Text(total.taskName).lineLimit(1).truncationMode(.tail)
                        Text(hm(total.duration)).font(TextRole.duration()).foregroundStyle(.secondary)
                            .layoutPriority(1)
                    }
                    .font(TextRole.detail)
                }
            }
        }
    }
}

// MARK: - The week row

/// The last seven days as small arches with their totals, oldest on the left so today sits on the right.
private struct DayRow: View {
    let selected: OverviewDay

    var body: some View {
        HStack(spacing: Spacing.small) {
            ForEach(OverviewFixture.days.reversed()) { day in
                let isSelected = day.id == selected.id
                VStack(spacing: Spacing.xSmall) {
                    HStack(spacing: Spacing.xSmall) {
                        Text(day.isToday ? "Today" : format(day.date, "EEE"))
                            .font(isSelected ? TextRole.captionEmphasis : TextRole.caption)
                        if !day.isToday {
                            Text(format(day.date, "d")).font(TextRole.caption).foregroundStyle(.secondary)
                        }
                    }
                    DayArch(
                        day: day, width: ArchLayout.miniArch, band: ArchLayout.miniBand, detail: .bands,
                        sharedAxis: .shared)
                    Text(day.entries.isEmpty ? "–" : hm(day.total()))
                        .font(TextRole.duration(.callout).weight(isSelected ? .semibold : .regular))
                        .foregroundStyle(day.entries.isEmpty ? .tertiary : .primary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, Spacing.small)
                .background {
                    RoundedRectangle(cornerRadius: CornerRadius.medium, style: .continuous)
                        .fill(isSelected ? Color.accentColor.opacity(Emphasis.hoverTint) : Color.clear)
                }
            }
        }
    }
}

// MARK: - The day overview

/// The arch, the bowl, the split by task and the week row. The panel and the window's detail both show it.
private struct DayOverview: View {
    let day: OverviewDay
    var selected: OverviewEntry?

    var body: some View {
        VStack(spacing: Spacing.large) {
            ZStack(alignment: .bottom) {
                DayArch(day: day, width: ArchLayout.archWidth, band: ArchLayout.band, selected: selected)
                Group {
                    if let selected { WorklogActions(entry: selected) } else { ArchSummary(day: day) }
                }
                .padding(.bottom, Spacing.small)
            }
            TaskShares(day: day)
                .padding(.horizontal, Spacing.large)
            Divider()
            DayRow(selected: day)
        }
        .frame(width: ArchLayout.archWidth)
    }
}

private struct DayHeader: View {
    let day: OverviewDay

    var body: some View {
        HStack(spacing: Spacing.small) {
            Text(day.title).font(TextRole.sectionTitle)
            Text(format(day.date, "EEEE, d MMMM")).font(TextRole.detail).foregroundStyle(.secondary)
            Spacer()
            Button("Previous day", systemImage: "chevron.left") {}
                .labelStyle(.iconOnly)
                .buttonStyle(.icon(.large))
            Button("Today") {}
                .disabled(day.isToday)
            Button("Next day", systemImage: "chevron.right") {}
                .labelStyle(.iconOnly)
                .buttonStyle(.icon(.large))
                .disabled(day.isToday)
        }
    }
}

/// The floating glass panel that the global shortcut opens.
private struct DayArchPanel: View {
    let day: OverviewDay
    var selected: OverviewEntry?

    var body: some View {
        VStack(spacing: 0) {
            DayHeader(day: day)
                .padding(.horizontal, Spacing.large)
                .padding(.vertical, Spacing.medium)
            Divider()
            DayOverview(day: day, selected: selected)
                .padding(.vertical, Spacing.medium)
            Divider()
            KeyHints(selecting: selected != nil)
        }
        .frame(width: ArchLayout.panelWidth)
        .glassEffect(.regular, in: .rect(cornerRadius: CornerRadius.large))
    }
}

/// The same overview as the main window's detail, opened by clicking "Today" at the top of the sidebar.
private struct DayArchWindow: View {
    let runtime: TrackerAppRuntime
    let day: OverviewDay
    var selected: OverviewEntry?
    @State private var columns: NavigationSplitViewVisibility = .all

    var body: some View {
        TrackerSplitLayout(columnVisibility: $columns) {
            TrackerSidebar(availability: runtime.features.trackingAvailability)
        } detail: {
            ScrollView {
                VStack(alignment: .leading, spacing: Spacing.large) {
                    DayHeader(day: day)
                    DayOverview(day: day, selected: selected)
                }
                .padding(.horizontal, Spacing.large)
                .padding(.vertical, Spacing.medium)
                .readingColumnWide()
            }
            .toolbar {
                ToolbarItem(placement: .principal) { TrackingPillView() }
                    .sharedBackgroundVisibility(.hidden)
            }
        }
        .toolbar(removing: .title)
    }
}

private extension View {
    func readingColumnWide() -> some View {
        frame(maxWidth: ArchLayout.archWidth + Spacing.large * 2).frame(maxWidth: .infinity)
    }
}

private struct KeyHints: View {
    let selecting: Bool

    var body: some View {
        HStack(spacing: Spacing.large) {
            hint("← →", "Day")
            hint("tab", "Next worklog")
            hint("return", selecting ? "Edit times" : "Select")
            hint("T", "Today")
            Spacer()
            hint("esc", selecting ? "Back" : "Close")
        }
        .font(TextRole.caption)
        .foregroundStyle(.secondary)
        .padding(.horizontal, Spacing.large)
        .padding(.vertical, Spacing.small)
    }

    private func hint(_ key: String, _ action: String) -> some View {
        HStack(spacing: Spacing.xSmall) {
            Text(key).font(TextRole.captionEmphasis)
            Text(action)
        }
    }
}

// MARK: - The menu bar header

/// The smallest form: a small arch heads the status item's menu, with the last days as a row of totals.
private struct MenuBarArch: View {
    let day: OverviewDay

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ZStack(alignment: .bottom) {
                DayArch(day: day, width: ArchLayout.menuArch, band: ArchLayout.menuBand, detail: .hours)
                ArchSummary(day: day, compact: true)
            }
            .frame(maxWidth: .infinity)
            .padding(.top, Spacing.small)
            weekTotals
                .padding(.horizontal, Spacing.medium)
                .padding(.top, Spacing.medium)
                .padding(.bottom, Spacing.small)
            Divider().padding(.vertical, Spacing.xSmall)
            menuItem("Open Day Arch", "⌃⌥⌘D")
            menuItem("Quick Track…", "")
            menuItem("Stop Checkout redesign", "")
            Divider().padding(.vertical, Spacing.xSmall)
            menuItem("Open Time Tracker", "")
        }
        .padding(.vertical, Spacing.xSmall)
        .frame(width: ArchLayout.menuWidth)
        .fixedSize()
        .background {
            RoundedRectangle(cornerRadius: CornerRadius.medium + Spacing.xSmall, style: .continuous)
                .fill(.regularMaterial)
                .shadow(color: .black.opacity(Emphasis.hoverTint), radius: Spacing.small, y: Spacing.xxSmall)
        }
    }

    private var weekTotals: some View {
        HStack(spacing: 0) {
            ForEach(OverviewFixture.days.reversed()) { day in
                VStack(spacing: Spacing.xxSmall) {
                    Text(day.isToday ? "Today" : format(day.date, "EEE"))
                        .font(day.isToday ? TextRole.captionEmphasis : TextRole.caption)
                        .foregroundStyle(day.isToday ? .primary : .secondary)
                    Text(day.entries.isEmpty ? "–" : hm(day.total()))
                        .font(TextRole.duration(.caption))
                        .foregroundStyle(day.entries.isEmpty ? .tertiary : .primary)
                }
                .frame(maxWidth: .infinity)
            }
        }
    }

    private func menuItem(_ title: String, _ shortcut: String) -> some View {
        HStack {
            Text(title)
            Spacer()
            Text(shortcut).foregroundStyle(.secondary)
        }
        .font(TextRole.body)
        .padding(.horizontal, Spacing.medium)
        .padding(.vertical, Spacing.xSmall)
    }
}

