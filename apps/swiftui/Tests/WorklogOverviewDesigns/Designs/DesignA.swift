import SwiftUI
import TrackerClient

// Design A: the day as a vertical calendar timeline.
//
// "Day" is the first destination in the sidebar, above the tasks, and the window opens on it. ⌘0 returns to it from a
// task; ⌘[ and ⌘] step through the last seven days. While the day is shown, it owns the totals: the day strip carries
// each day's total, the right column the split by task, and the sidebar turns into plain navigation. Selecting a
// worklog turns the right column into its inspector with the worklog actions.

let designScenarios: [DesignScenario] = [
    DesignScenario(name: "a-today", select: nil) { context in
        AnyView(DayOverviewWindow(context: context, dayIndex: 0, selectedID: nil))
    },
    DesignScenario(name: "a-past-day", select: nil) { context in
        AnyView(DayOverviewWindow(context: context, dayIndex: 1, selectedID: nil))
    },
    DesignScenario(name: "a-today-minimum", chrome: .window(NSSize(width: 760, height: 480)), select: nil) { context in
        AnyView(DayOverviewWindow(context: context, dayIndex: 0, selectedID: nil))
    },
    DesignScenario(name: "a-actions", select: nil) { context in
        AnyView(DayOverviewWindow(context: context, dayIndex: 0, selectedID: OverviewFixture.today[4].id))
    },
]

// MARK: - Constants

private enum DayMetrics {
    static let maximumHourHeight: CGFloat = 64
    static let minimumHourHeight: CGFloat = 40
    static let compactMinimumHourHeight: CGFloat = 30
    /// Room the timeline leaves before the first and after the last worklog, in hours.
    static let padding: Double = 0.5
    static let foldHeight: CGFloat = 32
    static let gutter: CGFloat = 48
    static let sideColumn: CGFloat = 248
    static let compactBreakpoint: CGFloat = 640
    static let stripe: CGFloat = 3
    static let minimumBlock: CGFloat = 18
    static let twoLineBlock: CGFloat = 34
    static let gapLabel: CGFloat = 14
    /// Gaps shorter than this many hours stay unmarked.
    static let markedGap: Double = 0.25
    /// Empty stretches longer than this many hours fold into one band.
    static let foldAfter: Double = 2
    static let blockFill = 0.16
    static let selectedFill = 0.26
    static let shareTrack: CGFloat = 4
    static let chipHeight: CGFloat = 36
    static let compactChipHeight: CGFloat = 30
    static let summaryBar: CGFloat = 8
    /// Worklogs shorter than this many hours show only the task name; the times move to the tooltip.
    static let shortWorklog: Double = 20.0 / 60
    static let hourLabelLift: CGFloat = 7
    /// An hour label closer than this to the "now" label gives way to it.
    static let nowLabelClearance: CGFloat = 14
    static let actionBarHeight: CGFloat = 24
    static let grip = CGSize(width: 28, height: 4)
    /// How far the "now" needle reaches past the block on each side.
    static let needleOverhang: CGFloat = 4
}

private func formatter(_ format: String) -> DateFormatter {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_GB")
    formatter.timeZone = OverviewFixture.calendar.timeZone
    formatter.dateFormat = format
    return formatter
}

private let clockFormatter = formatter("H:mm")
private let weekdayFormatter = formatter("EEE")
private let longDateFormatter = formatter("EEEE, d MMMM")

/// The fixture's time, floored to the minute so the overview matches the sidebar and the pill.
private let overviewNow = Date(
    timeIntervalSinceReferenceDate: (OverviewFixture.now.timeIntervalSinceReferenceDate / 60).rounded(.down) * 60)

private func clock(_ date: Date) -> String { clockFormatter.string(from: date) }

private func shortDuration(_ interval: TimeInterval) -> String {
    DurationText(duration: interval.rounded()).hoursAndMinutes
}

private func spokenGap(_ interval: TimeInterval) -> String {
    let minutes = Int((interval / 60).rounded())
    if minutes < 60 { return "\(minutes) min" }
    return minutes % 60 == 0 ? "\(minutes / 60) h" : "\(minutes / 60) h \(minutes % 60) min"
}

private func relativeName(_ day: OverviewDay) -> String? {
    let calendar = OverviewFixture.calendar
    if day.isToday { return "Today" }
    let yesterday = calendar.date(byAdding: .day, value: -1, to: overviewNow)!
    return calendar.isDate(day.date, inSameDayAs: yesterday) ? "Yesterday" : nil
}

// MARK: - Day model

/// A worklog's part inside one day, in wall-clock hours from 0 to 24.
private struct DayBlock: Identifiable {
    let entry: OverviewEntry
    let startHour: Double
    let endHour: Double
    let fromPreviousDay: Bool
    let intoNextDay: Bool
    var id: String { entry.id }
    var color: Color { entry.color }
    var partDuration: TimeInterval { (endHour - startHour) * 3600 }

    var range: String {
        let start =
            fromPreviousDay ? "\(weekdayFormatter.string(from: entry.start)) \(clock(entry.start))" : clock(entry.start)
        guard let end = entry.end else { return "\(start) – now" }
        let endText = intoNextDay ? "\(weekdayFormatter.string(from: end)) \(clock(end))" : clock(end)
        return "\(start) – \(endText)"
    }
}

private func hours(_ date: Date, in day: OverviewDay) -> Double {
    date.timeIntervalSince(day.date) / 3600
}

private func blocks(of day: OverviewDay) -> [DayBlock] {
    day.entries.map { entry in
        let start = hours(entry.start, in: day)
        let end = hours(entry.end ?? overviewNow, in: day)
        return DayBlock(
            entry: entry, startHour: max(0, start), endHour: min(24, end), fromPreviousDay: start < 0,
            intoNextDay: end > 24)
    }
    .sorted { $0.startHour < $1.startHour }
}

/// The vertical axis: stretches drawn to scale from half an hour before the first worklog to half an hour after the
/// last one (or now), with long empty stretches folded into a short band.
private struct DayAxis {
    enum Part {
        case hours(from: Double, to: Double)
        case fold(from: Double, to: Double)
    }

    let parts: [Part]
    let hourHeight: CGFloat

    init(day: OverviewDay, hourHeight: CGFloat) {
        self.hourHeight = hourHeight
        var windows = blocks(of: day).map {
            (max(0, $0.startHour - DayMetrics.padding), min(24, $0.endHour + DayMetrics.padding))
        }
        if day.isToday {
            let now = hours(overviewNow, in: day)
            windows.append((now - DayMetrics.padding, min(24, now + DayMetrics.padding)))
        }
        if windows.isEmpty { windows = [(9, 17)] }
        windows.sort { $0.0 < $1.0 }
        var merged: [(Double, Double)] = []
        for window in windows {
            if let last = merged.last, window.0 - last.1 <= DayMetrics.foldAfter {
                merged[merged.count - 1].1 = max(last.1, window.1)
            } else {
                merged.append(window)
            }
        }
        var parts: [Part] = []
        for (index, window) in merged.enumerated() {
            if index > 0 { parts.append(.fold(from: merged[index - 1].1, to: window.0)) }
            parts.append(.hours(from: window.0, to: window.1))
        }
        self.parts = parts
    }

    private func height(of part: Part) -> CGFloat {
        switch part {
        case .hours(let from, let to): return CGFloat(to - from) * hourHeight
        case .fold: return DayMetrics.foldHeight
        }
    }

    var height: CGFloat { parts.reduce(0) { $0 + height(of: $1) } }
    var foldCount: Int { parts.filter { if case .fold = $0 { true } else { false } }.count }
    var drawnHours: Double {
        parts.reduce(0) { sum, part in
            if case .hours(let from, let to) = part { return sum + to - from }
            return sum
        }
    }

    /// The offset of a wall-clock hour, or nil when it falls outside the drawn stretches.
    func y(_ hour: Double) -> CGFloat? {
        var offset: CGFloat = 0
        for part in parts {
            if case .hours(let from, let to) = part, hour >= from - 0.001, hour <= to + 0.001 {
                return offset + CGFloat(hour - from) * hourHeight
            }
            offset += height(of: part)
        }
        return nil
    }

    func top(of index: Int) -> CGFloat { parts.prefix(index).reduce(0) { $0 + height(of: $1) } }

    var labeledHours: [Int] {
        parts.flatMap { part -> [Int] in
            guard case .hours(let from, let to) = part else { return [] }
            let first = Int(from.rounded(.up))
            let last = Int(to.rounded(.down))
            return first <= last ? Array(first...last) : []
        }
    }
}

/// An untracked stretch between two worklogs that the axis draws to scale.
private struct DayGap: Identifiable {
    let startHour: Double
    let endHour: Double
    var id: Double { startHour }
    var duration: TimeInterval { (endHour - startHour) * 3600 }
}

private func gaps(in blocks: [DayBlock], axis: DayAxis) -> [DayGap] {
    var result: [DayGap] = []
    var end: Double?
    for block in blocks {
        if let end, block.startHour - end >= DayMetrics.markedGap, let top = axis.y(end),
            let bottom = axis.y(block.startHour), abs(bottom - top - (block.startHour - end) * axis.hourHeight) < 1
        {
            result.append(DayGap(startHour: end, endHour: block.startHour))
        }
        end = max(end ?? 0, block.endHour)
    }
    return result
}

// MARK: - Window

private struct DayOverviewWindow: View {
    let context: DesignContext
    let dayIndex: Int
    let selectedID: String?

    var body: some View {
        TrackerSplitLayout(columnVisibility: .constant(.all)) {
            OverviewSidebar()
                .toolbar {
                    ToolbarItemGroup(placement: .automatic) {
                        Button {} label: { Label("Settings", systemImage: "gearshape") }
                        TrackerSidebarToolbar()
                    }
                }
        } detail: {
            DayOverview(dayIndex: dayIndex, selectedID: selectedID)
                .toolbar {
                    ToolbarItem(placement: .principal) {
                        TrackingPillView()
                    }
                    .sharedBackgroundVisibility(.hidden)
                }
        }
        .toolbar(removing: .title)
        .navigationTitle("Day")
        .frame(minWidth: 760, minHeight: 480)
    }
}

// MARK: - Sidebar

/// The sidebar keeps its shape in every mode. Its first row is the destination "Today": the day's total and its split
/// by task, the summary the sidebar always had, now selectable. The task rows keep their totals.
private struct OverviewSidebar: View {
    @Environment(TaskCatalogStore.self) private var catalog

    var body: some View {
        VStack(spacing: 0) {
            List(selection: .constant(Optional("day"))) {
                DayDestinationRow()
                    .tag("day")
                Section {
                    ForEach(catalog.visibleTasks) { task in
                        OverviewTaskRow(task: task).tag(task.id)
                    }
                } header: {
                    Picker("Tasks", selection: .constant(TaskTab.active)) {
                        ForEach(TaskTab.allCases) { tab in Text(tab.rawValue).tag(tab) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, Spacing.xSmall)
                }
            }
            .listStyle(.sidebar)
            Divider()
            ConnectionSummary()
        }
    }
}

/// Today's summary as a sidebar destination: selecting it shows the day.
private struct DayDestinationRow: View {
    @Environment(DailyTotalsStore.self) private var dailyTotals

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.small) {
            HStack(alignment: .firstTextBaseline, spacing: Spacing.small) {
                Image(systemName: "calendar.day.timeline.left")
                    .font(TextRole.heading)
                    .foregroundStyle(Color.accentColor)
                Text("Today")
                    .font(TextRole.heading)
                    .foregroundStyle(.secondary)
                if let seconds = dailyTotals.dayTotal.map(Int.init) {
                    DurationLabel(duration: DurationText(seconds: seconds))
                        .font(TextRole.dayTotal)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                }
                Spacer(minLength: Spacing.xSmall)
                Text("⌘0")
                    .font(TextRole.duration(.caption))
                    .foregroundStyle(.tertiary)
            }
            GeometryReader { proxy in
                let shares = dailyTotals.shares
                let gaps = CGFloat(max(0, shares.count - 1)) * Spacing.xxSmall
                HStack(spacing: Spacing.xxSmall) {
                    ForEach(shares) { share in
                        RoundedRectangle(cornerRadius: CornerRadius.small, style: .continuous)
                            .fill(ColorRole.task(TaskColor.forTaskID(share.taskID)))
                            .frame(width: max(DayMetrics.shareTrack, (proxy.size.width - gaps) * share.fraction))
                    }
                }
            }
            .frame(height: DayMetrics.summaryBar)
        }
        .padding(.vertical, Spacing.small)
        .help("Show the day's worklogs (⌘0)")
    }
}

private struct OverviewTaskRow: View {
    let task: TaskItem
    @Environment(TrackingStore.self) private var tracking
    @Environment(DailyTotalsStore.self) private var dailyTotals

    var body: some View {
        let isRunning = tracking.active?.taskId == task.id
        let total = dailyTotals.taskTotal(taskID: task.id).content
        HStack(spacing: Spacing.small) {
            TaskIndicatorView(taskID: task.id, isRunning: isRunning, hasTimeToday: total?.hasTime == true)
            VStack(alignment: .leading, spacing: Spacing.xxSmall) {
                Text(task.name).lineLimit(1).truncationMode(.tail)
                Group {
                    if let active = tracking.active, isRunning {
                        Text("Running since \(localTimestamp(active.start))")
                    } else {
                        Text(dailyTotals.lastTracked(task).text)
                    }
                }
                .font(TextRole.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }
            .padding(.vertical, Spacing.xSmall)
            Spacer(minLength: Spacing.xSmall)
            if let seconds = total?.shownSeconds(isRunning: isRunning) {
                DurationLabel(duration: DurationText(seconds: seconds))
                    .font(TextRole.duration())
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .fixedSize()
            }
        }
    }
}

// MARK: - Overview

private struct DayOverview: View {
    let dayIndex: Int
    let selectedID: String?

    private var day: OverviewDay { OverviewFixture.days[dayIndex] }

    var body: some View {
        GeometryReader { proxy in
            let compact = proxy.size.width < DayMetrics.compactBreakpoint
            VStack(spacing: 0) {
                VStack(alignment: .leading, spacing: compact ? Spacing.small : Spacing.medium) {
                    DayHeader(day: day, compact: compact)
                    DayStrip(selectedIndex: dayIndex, compact: compact)
                    if compact { CompactTotals(day: day) }
                }
                .padding(.horizontal, compact ? Spacing.large : Spacing.xLarge)
                .padding(.top, compact ? Spacing.xSmall : Spacing.small)
                .padding(.bottom, compact ? Spacing.small : Spacing.medium)
                Divider()
                HStack(alignment: .top, spacing: 0) {
                    GeometryReader { scrollProxy in
                        let hourHeight = fittedHourHeight(
                            available: scrollProxy.size.height - 2 * Spacing.medium, compact: compact)
                        ScrollView {
                            DayTimeline(day: day, selectedID: selectedID, hourHeight: hourHeight)
                                .padding(.leading, Spacing.small)
                                .padding(.trailing, compact ? Spacing.large : Spacing.xLarge)
                                .padding(.vertical, Spacing.medium)
                        }
                        // A day taller than the window opens at now today, at its first worklog otherwise.
                        .defaultScrollAnchor(day.isToday ? .bottom : .top, for: .initialOffset)
                        .defaultScrollAnchor(.top, for: .alignment)
                    }
                    if !compact {
                        Divider()
                        Group {
                            if let selected = day.entries.first(where: { $0.id == selectedID }) {
                                WorklogInspector(entry: selected, day: day)
                            } else {
                                DayBreakdown(day: day)
                            }
                        }
                        .frame(width: DayMetrics.sideColumn)
                    }
                }
            }
        }
    }

    /// Stretches the hours to fill the window, and shrinks them for a long day down to a readable height.
    private func fittedHourHeight(available: CGFloat, compact: Bool) -> CGFloat {
        let axis = DayAxis(day: day, hourHeight: 1)
        let fitted = (available - CGFloat(axis.foldCount) * DayMetrics.foldHeight) / max(1, axis.drawnHours)
        let minimum = compact ? DayMetrics.compactMinimumHourHeight : DayMetrics.minimumHourHeight
        return min(DayMetrics.maximumHourHeight, max(minimum, fitted.rounded(.down)))
    }
}

/// The day's name and date, and the buttons that step through the days.
private struct DayHeader: View {
    let day: OverviewDay
    let compact: Bool

    var body: some View {
        let relative = relativeName(day)
        HStack(alignment: .firstTextBaseline, spacing: Spacing.medium) {
            Text(relative ?? longDateFormatter.string(from: day.date))
                .font(compact ? TextRole.sectionTitle : TextRole.display)
                .lineLimit(1)
            if relative != nil {
                Text(longDateFormatter.string(from: day.date))
                    .font(TextRole.detail)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: Spacing.small)
            ControlGroup {
                Button {} label: { Label("Previous day", systemImage: "chevron.left") }
                    .help("Previous day (⌘[)")
                Button("Today") {}
                    .disabled(day.isToday)
                    .help("Today (⌘0)")
                Button {} label: { Label("Next day", systemImage: "chevron.right") }
                    .disabled(day.isToday)
                    .help("Next day (⌘])")
            }
            .controlSize(compact ? .small : .regular)
            .fixedSize()
        }
    }
}

/// The last seven days, oldest first. Each chip carries the day's total and its split by task, so the strip is where
/// the overview shows day totals.
private struct DayStrip: View {
    let selectedIndex: Int
    let compact: Bool

    var body: some View {
        HStack(spacing: compact ? Spacing.xSmall : Spacing.small) {
            ForEach(Array(OverviewFixture.days.enumerated().reversed()), id: \.element.id) { index, day in
                DayChip(day: day, isSelected: index == selectedIndex, compact: compact)
            }
        }
    }
}

private struct DayChip: View {
    let day: OverviewDay
    let isSelected: Bool
    let compact: Bool

    var body: some View {
        let total = day.total(now: overviewNow)
        let shape = RoundedRectangle(cornerRadius: CornerRadius.medium, style: .continuous)
        let weekday = weekdayFormatter.string(from: day.date)
        VStack(alignment: .leading, spacing: Spacing.xSmall) {
            HStack(alignment: .firstTextBaseline, spacing: Spacing.xSmall) {
                Text(compact ? String(weekday.prefix(2)) : weekday)
                    .font(TextRole.captionEmphasis)
                    .foregroundStyle(day.isToday ? Color.accentColor : isSelected ? Color.primary : Color.secondary)
                Text("\(OverviewFixture.calendar.component(.day, from: day.date))")
                    .font(TextRole.caption)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                if !compact {
                    Spacer(minLength: 0)
                    Text(total > 0 ? shortDuration(total) : "–")
                        .font(TextRole.duration(.callout).weight(.semibold))
                        .foregroundStyle(total > 0 ? Color.primary : Color.secondary)
                }
            }
            .lineLimit(1)
            ShareTrack(day: day)
        }
        .padding(.vertical, Spacing.xSmall + Spacing.xxSmall)
        .padding(.horizontal, compact ? Spacing.xSmall + Spacing.xxSmall : Spacing.small)
        .frame(maxWidth: .infinity, minHeight: compact ? DayMetrics.compactChipHeight : DayMetrics.chipHeight)
        .background(shape.fill(isSelected ? AnyShapeStyle(.quinary) : AnyShapeStyle(.clear)))
        .overlay {
            shape.strokeBorder(
                isSelected ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.quaternary),
                lineWidth: isSelected ? BorderWidth.focus : BorderWidth.hairline)
        }
        .help("\(longDateFormatter.string(from: day.date)): \(shortDuration(total))")
    }
}

/// A thin bar split by task, as wide as the day's share of the longest day in the strip.
private struct ShareTrack: View {
    let day: OverviewDay

    var body: some View {
        let longest = OverviewFixture.days.map { $0.total(now: overviewNow) }.max() ?? 1
        let totals = day.totalsByTask(now: overviewNow)
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(.quinary)
                HStack(spacing: 1) {
                    ForEach(totals, id: \.taskID) { item in
                        Rectangle()
                            .fill(ColorRole.task(TaskColor.forTaskID(item.taskID)))
                            .frame(width: max(1, proxy.size.width * item.duration / longest - 1))
                    }
                }
                .clipShape(Capsule())
            }
        }
        .frame(height: DayMetrics.shareTrack)
    }
}

// MARK: - Timeline

private struct DayTimeline: View {
    let day: OverviewDay
    let selectedID: String?
    let hourHeight: CGFloat

    var body: some View {
        let dayBlocks = blocks(of: day)
        let axis = DayAxis(day: day, hourHeight: hourHeight)
        let running = day.isToday ? dayBlocks.first { $0.entry.isRunning } : nil
        let nowY = day.isToday ? axis.y(hours(overviewNow, in: day)) : nil
        ZStack(alignment: .topLeading) {
            hourGrid(axis, nowY: nowY)
            folds(axis, blocks: dayBlocks)
            ForEach(gaps(in: dayBlocks, axis: axis)) { gap in
                GapMark(gap: gap, axis: axis)
            }
            ForEach(dayBlocks) { block in
                if let top = axis.y(block.startHour), let bottom = axis.y(block.endHour) {
                    WorklogBlock(
                        block: block, height: max(DayMetrics.minimumBlock, bottom - top),
                        isSelected: block.id == selectedID
                    )
                    .padding(.leading, DayMetrics.gutter)
                    .offset(y: top)
                }
            }
            if let nowY {
                NowNeedle(color: running?.color)
                    .offset(y: nowY - Spacing.small)
            }
            if day.entries.isEmpty {
                VStack(spacing: Spacing.small) {
                    Image(systemName: "calendar.badge.clock").font(TextRole.placeholder)
                    Text("Nothing tracked on this day").font(TextRole.placeholder)
                }
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity)
                .padding(.leading, DayMetrics.gutter)
                .offset(y: axis.height / 3)
            }
        }
        .frame(maxWidth: .infinity, minHeight: axis.height, alignment: .topLeading)
    }

    private func hourGrid(_ axis: DayAxis, nowY: CGFloat?) -> some View {
        ForEach(axis.labeledHours, id: \.self) { hour in
            if let y = axis.y(Double(hour)) {
                ZStack(alignment: .topLeading) {
                    Rectangle()
                        .fill(.quaternary)
                        .frame(height: BorderWidth.hairline)
                        .padding(.leading, DayMetrics.gutter - Spacing.xSmall)
                        .offset(y: y)
                    if nowY.map({ abs($0 - y) >= DayMetrics.nowLabelClearance }) ?? true {
                        Text(hour == 24 ? "0:00" : "\(hour):00")
                            .font(TextRole.duration(.caption))
                            .foregroundStyle(.tertiary)
                            .frame(width: DayMetrics.gutter - Spacing.small, alignment: .trailing)
                            .offset(y: y - DayMetrics.hourLabelLift)
                    }
                }
            }
        }
    }

    private func folds(_ axis: DayAxis, blocks: [DayBlock]) -> some View {
        ForEach(Array(axis.parts.enumerated()), id: \.offset) { index, part in
            if case .fold(let from, let to) = part {
                let lastEnd = blocks.map(\.endHour).filter { $0 <= from }.max() ?? from
                let nextStart = blocks.map(\.startHour).filter { $0 >= to }.min() ?? to
                FoldBand(untracked: (nextStart - lastEnd) * 3600)
                    .padding(.leading, DayMetrics.gutter)
                    .frame(height: DayMetrics.foldHeight - Spacing.small)
                    .offset(y: axis.top(of: index) + Spacing.xSmall)
            }
        }
    }
}

/// A long empty stretch, folded so the morning and the evening fit on one screen.
private struct FoldBand: View {
    let untracked: TimeInterval

    var body: some View {
        HStack(spacing: Spacing.small) {
            Image(systemName: "moon.zzz")
                .font(TextRole.statusGlyph)
            Text("\(spokenGap(untracked)) untracked")
                .font(TextRole.caption)
        }
        .foregroundStyle(.tertiary)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            ZigzagEdges()
                .stroke(.quaternary, lineWidth: BorderWidth.hairline)
        }
    }
}

private struct ZigzagEdges: Shape {
    nonisolated func path(in rect: CGRect) -> Path {
        var path = Path()
        for y in [rect.minY, rect.maxY] {
            path.move(to: CGPoint(x: rect.minX, y: y))
            var x = rect.minX
            var up = true
            while x < rect.maxX {
                x = min(rect.maxX, x + 6)
                path.addLine(to: CGPoint(x: x, y: y + (up ? -2 : 2)))
                up.toggle()
            }
        }
        return path
    }
}

/// An untracked stretch between two worklogs: a dashed outline with its length.
private struct GapMark: View {
    let gap: DayGap
    let axis: DayAxis

    var body: some View {
        if let top = axis.y(gap.startHour), let bottom = axis.y(gap.endHour) {
            let height = bottom - top - Spacing.xSmall
            RoundedRectangle(cornerRadius: CornerRadius.small, style: .continuous)
                .strokeBorder(.quaternary, style: StrokeStyle(lineWidth: BorderWidth.hairline, dash: [3, 3]))
                .overlay {
                    if height >= DayMetrics.gapLabel {
                        Text("\(spokenGap(gap.duration)) untracked")
                            .font(TextRole.caption)
                            .foregroundStyle(.tertiary)
                    }
                }
                .frame(height: max(0, height))
                .padding(.leading, DayMetrics.gutter)
                .offset(y: top + Spacing.xxSmall)
        }
    }
}

/// One worklog's part of the day, as tall as its time. The running one is hatched and ends at the "now" needle.
private struct WorklogBlock: View {
    let block: DayBlock
    let height: CGFloat
    let isSelected: Bool

    private var color: Color { block.color }

    var body: some View {
        let shape = UnevenRoundedRectangle(
            topLeadingRadius: block.fromPreviousDay ? 0 : CornerRadius.small,
            bottomLeadingRadius: block.intoNextDay ? 0 : CornerRadius.small,
            bottomTrailingRadius: block.intoNextDay ? 0 : CornerRadius.small,
            topTrailingRadius: block.fromPreviousDay ? 0 : CornerRadius.small, style: .continuous)
        ZStack(alignment: .topLeading) {
            shape.fill(Color(nsColor: .windowBackgroundColor))
            shape.fill(color.opacity(isSelected ? DayMetrics.selectedFill : DayMetrics.blockFill))
            if block.entry.isRunning {
                Hatching(color: color).clipShape(shape)
            }
            Rectangle().fill(color).frame(width: DayMetrics.stripe)
            label
                .padding(.leading, DayMetrics.stripe + Spacing.small)
                .padding(.trailing, Spacing.small)
                .padding(.vertical, Spacing.xSmall)
        }
        .clipShape(shape)
        .overlay {
            if isSelected {
                shape.strokeBorder(color, lineWidth: BorderWidth.focus)
            } else if block.entry.isRunning {
                shape.strokeBorder(color, lineWidth: BorderWidth.hairline)
            }
        }
        .overlay(alignment: .bottomTrailing) {
            if isSelected {
                BlockActionBar()
                    .padding(Spacing.xSmall)
            }
        }
        .overlay {
            if isSelected { ResizeGrips(color: color) }
        }
        .frame(height: height)
        .frame(maxWidth: .infinity)
        .padding(.vertical, BorderWidth.hairline)
        .help("\(block.entry.taskName), \(block.range), \(shortDuration(block.partDuration))")
    }

    private var duration: some View {
        Text(shortDuration(block.partDuration))
            .font(TextRole.duration(.caption).weight(.semibold))
            .foregroundStyle(block.entry.isRunning ? color : Color.primary)
    }

    @ViewBuilder private var label: some View {
        if block.endHour - block.startHour < DayMetrics.shortWorklog {
            Text(block.entry.taskName)
                .font(TextRole.captionEmphasis)
                .lineLimit(1)
        } else if height >= DayMetrics.twoLineBlock {
            VStack(alignment: .leading, spacing: Spacing.xxSmall) {
                HStack(alignment: .firstTextBaseline, spacing: Spacing.small) {
                    Text(block.entry.taskName)
                        .font(TextRole.captionEmphasis)
                        .lineLimit(1)
                    Spacer(minLength: Spacing.xSmall)
                    duration
                }
                rangeText
            }
        } else {
            HStack(spacing: Spacing.small) {
                Text(block.entry.taskName).font(TextRole.captionEmphasis).lineLimit(1)
                rangeText
                Spacer(minLength: Spacing.xSmall)
                duration
            }
        }
    }

    private var rangeText: some View {
        Text(block.range)
            .font(TextRole.duration(.caption))
            .fontWeight(block.entry.isRunning ? .semibold : .regular)
            .foregroundStyle(block.entry.isRunning ? color : Color.secondary)
            .lineLimit(1)
    }
}

private struct Hatching: View {
    let color: Color

    var body: some View {
        Canvas { context, size in
            var path = Path()
            var x = -size.height
            while x < size.width {
                path.move(to: CGPoint(x: x, y: size.height))
                path.addLine(to: CGPoint(x: x + size.height, y: 0))
                x += 7
            }
            context.stroke(path, with: .color(color.opacity(Emphasis.halo)), lineWidth: 1)
        }
    }
}

/// The handles on a selected block's edges. Dragging one corrects the start or the end, like "Edit times…".
private struct ResizeGrips: View {
    let color: Color

    var body: some View {
        VStack {
            grip.offset(y: -DayMetrics.grip.height / 2)
            Spacer()
            grip.offset(y: DayMetrics.grip.height / 2)
        }
    }

    private var grip: some View {
        Capsule()
            .fill(color)
            .frame(width: DayMetrics.grip.width, height: DayMetrics.grip.height)
            .overlay(Capsule().strokeBorder(Color(nsColor: .windowBackgroundColor), lineWidth: BorderWidth.hairline))
    }
}

/// The hover and selection actions of a worklog block. The same actions sit in its context menu and in the inspector.
private struct BlockActionBar: View {
    var body: some View {
        HStack(spacing: Spacing.xxSmall) {
            icon("clock.arrow.2.circlepath", help: "Edit times…")
            icon("scissors", help: "Split…")
            icon("arrow.turn.up.right", help: "Move to task…")
            Divider().frame(height: IconSize.regular - Spacing.xSmall)
            icon("trash", help: "Delete…")
        }
        .padding(.horizontal, Spacing.xSmall)
        .frame(height: DayMetrics.actionBarHeight)
        .glassEffect(.regular, in: .capsule)
    }

    private func icon(_ name: String, help: String) -> some View {
        Image(systemName: name)
            .font(TextRole.statusGlyph)
            .foregroundStyle(.primary)
            .frame(width: IconSize.button, height: IconSize.button)
            .help(help)
    }
}

/// The current time: a needle in the running task's color across the end of its block, as the history bar draws it,
/// and the time in the hour gutter. Without a running worklog it falls back to a neutral hairline.
private struct NowNeedle: View {
    let color: Color?

    var body: some View {
        HStack(spacing: 0) {
            Text(clock(overviewNow))
                .font(TextRole.duration(.caption).weight(.semibold))
                .foregroundStyle(color ?? Color.secondary)
                .frame(width: DayMetrics.gutter - Spacing.small, alignment: .trailing)
                .padding(.trailing, Spacing.small - DayMetrics.needleOverhang)
            Capsule()
                .fill(color ?? Color.secondary)
                .frame(height: BorderWidth.needle + 1)
                .padding(.trailing, -DayMetrics.needleOverhang)
        }
        .frame(height: Spacing.large)
    }
}

// MARK: - Breakdown and inspector

/// The right column: the split by task, longest first, then how the day was spread. The day's total lives in the
/// strip's chip above, so this column doesn't repeat it.
private struct DayBreakdown: View {
    let day: OverviewDay

    var body: some View {
        let totals = day.totalsByTask(now: overviewNow)
        let total = day.total(now: overviewNow)
        let runningTask = day.entries.first { $0.isRunning }?.taskID
        VStack(alignment: .leading, spacing: Spacing.large) {
            Text("By task")
                .font(TextRole.heading)
                .foregroundStyle(.secondary)
            if totals.isEmpty {
                Text("Nothing tracked").font(TextRole.detail).foregroundStyle(.tertiary)
            } else {
                VStack(alignment: .leading, spacing: Spacing.medium) {
                    ForEach(totals, id: \.taskID) { item in
                        TaskTotalRow(
                            taskID: item.taskID, name: item.taskName, duration: item.duration,
                            fraction: item.duration / max(total, 1), isRunning: item.taskID == runningTask)
                    }
                }
                Divider()
                DayFacts(day: day)
            }
            Spacer(minLength: 0)
            Text("Click a worklog for its actions. Double-click to edit its times.")
                .font(TextRole.caption)
                .foregroundStyle(.tertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(Spacing.large)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

/// When the day started and ended, and how much of that span went untracked.
private struct DayFacts: View {
    let day: OverviewDay

    var body: some View {
        let dayBlocks = blocks(of: day)
        let first = dayBlocks.first
        let last = dayBlocks.max { $0.endHour < $1.endHour }
        // Gaps long enough to fold, such as a night, don't count as untracked work time.
        let untracked = zip(dayBlocks, dayBlocks.dropFirst()).reduce(0.0) { sum, pair in
            let gap = pair.1.startHour - pair.0.endHour
            return gap > DayMetrics.foldAfter + 2 * DayMetrics.padding ? sum : sum + max(0, gap) * 3600
        }
        Grid(alignment: .leading, horizontalSpacing: Spacing.medium, verticalSpacing: Spacing.small) {
            fact("Started", first.map { $0.fromPreviousDay ? $0.range.components(separatedBy: " – ")[0] : clock(day.date.addingTimeInterval($0.startHour * 3600)) } ?? "–")
            fact("Ended", last.map { $0.entry.isRunning ? "Still running" : clock(day.date.addingTimeInterval($0.endHour * 3600)) } ?? "–")
            fact("Untracked", spokenGap(max(0, untracked)))
            fact("Worklogs", "\(day.entries.count)")
        }
        .font(TextRole.detail)
    }

    private func fact(_ label: String, _ value: String) -> some View {
        GridRow {
            Text(label).foregroundStyle(.secondary)
            Text(value).monospacedDigit()
        }
    }
}

private struct TaskTotalRow: View {
    let taskID: String
    let name: String
    let duration: TimeInterval
    let fraction: Double
    let isRunning: Bool

    var body: some View {
        let color = ColorRole.task(TaskColor.forTaskID(taskID))
        VStack(alignment: .leading, spacing: Spacing.xSmall) {
            HStack(alignment: .firstTextBaseline, spacing: Spacing.small) {
                TaskIndicatorView(taskID: taskID, isRunning: isRunning, hasTimeToday: true)
                    .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 4 }
                Text(name)
                    .font(TextRole.detailEmphasis)
                    .lineLimit(2)
                Spacer(minLength: Spacing.xSmall)
                DurationLabel(duration: DurationText(duration: duration.rounded()))
                    .font(TextRole.duration(.callout))
                    .fontWeight(isRunning ? .semibold : .regular)
                    .foregroundStyle(isRunning ? color : Color.primary)
                    .fixedSize()
            }
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Capsule().fill(.quinary)
                    Capsule().fill(color).frame(width: max(DayMetrics.shareTrack, proxy.size.width * fraction))
                }
            }
            .frame(height: DayMetrics.shareTrack)
            .padding(.leading, IconSize.regular + Spacing.small)
        }
    }
}

/// The compact window's split by task: one entry per task under the day strip.
private struct CompactTotals: View {
    let day: OverviewDay

    var body: some View {
        let runningTask = day.entries.first { $0.isRunning }?.taskID
        HStack(spacing: Spacing.medium) {
            ForEach(day.totalsByTask(now: overviewNow), id: \.taskID) { item in
                let color = ColorRole.task(TaskColor.forTaskID(item.taskID))
                HStack(spacing: Spacing.xSmall) {
                    Circle().fill(color).frame(width: IconSize.marker - 2, height: IconSize.marker - 2)
                    Text(item.taskName).lineLimit(1).truncationMode(.tail)
                    Text(shortDuration(item.duration))
                        .monospacedDigit()
                        .fontWeight(.semibold)
                        .foregroundStyle(item.taskID == runningTask ? color : Color.primary)
                        .fixedSize()
                }
                .font(TextRole.caption)
                .help(item.taskName)
            }
            Spacer(minLength: 0)
        }
    }
}

/// The selected worklog in the side column, with its actions. Escape returns to the split by task, and the arrow keys
/// select the previous or next worklog.
private struct WorklogInspector: View {
    let entry: OverviewEntry
    let day: OverviewDay

    var body: some View {
        let color = entry.color
        VStack(alignment: .leading, spacing: Spacing.large) {
            HStack {
                Text("Worklog").font(TextRole.heading).foregroundStyle(.secondary)
                Spacer()
                Image(systemName: "xmark")
                    .font(TextRole.statusGlyph)
                    .foregroundStyle(.secondary)
                    .frame(width: IconSize.button, height: IconSize.button)
                    .background(.quinary, in: Circle())
                    .help("Close (Esc)")
            }
            VStack(alignment: .leading, spacing: Spacing.small) {
                HStack(spacing: Spacing.small) {
                    Circle().fill(color).frame(width: IconSize.marker, height: IconSize.marker)
                    Text(entry.taskName).font(TextRole.detailEmphasis).lineLimit(2)
                }
                DurationLabel(duration: DurationText(duration: entry.duration(now: overviewNow).rounded()))
                    .font(TextRole.dayTotal)
                Text("\(clock(entry.start)) – \(entry.end.map(clock) ?? "now")")
                    .font(TextRole.duration(.title3))
                    .foregroundStyle(.secondary)
            }
            VStack(spacing: Spacing.xxSmall) {
                action("Edit times…", icon: "clock.arrow.2.circlepath", key: "↩", highlighted: true)
                action("Split…", icon: "scissors", key: nil)
                action("Move to task…", icon: "arrow.turn.up.right", key: nil)
                Divider().padding(.vertical, Spacing.xSmall)
                action("Delete…", icon: "trash", key: "⌫", destructive: true)
            }
            Spacer(minLength: 0)
            Text("↑ ↓ previous or next worklog · Esc closes")
                .font(TextRole.caption)
                .foregroundStyle(.tertiary)
        }
        .padding(Spacing.large)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func action(
        _ title: String, icon: String, key: String?, highlighted: Bool = false, destructive: Bool = false
    ) -> some View {
        HStack(spacing: Spacing.small) {
            Image(systemName: icon)
                .frame(width: IconSize.regular)
            Text(title)
            Spacer()
            if let key {
                Text(key).foregroundStyle(.tertiary)
            }
        }
        .font(TextRole.body)
        .foregroundStyle(destructive ? ColorRole.error : Color.primary)
        .padding(.horizontal, Spacing.small)
        .padding(.vertical, Spacing.small - Spacing.xxSmall)
        .background(
            RoundedRectangle(cornerRadius: CornerRadius.small, style: .continuous)
                .fill(highlighted ? AnyShapeStyle(.quinary) : AnyShapeStyle(.clear)))
    }
}
