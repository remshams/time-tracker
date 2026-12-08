import SwiftUI
import TrackerClient

// Design C: day swimlanes. "Days" is the first row of the sidebar, above the tasks, and the window opens on it. The row
// carries today's total and its split by task, so it replaces the sidebar's Today summary. ⌘0 selects it.
// The detail shows one horizontal lane per day on a shared hour axis: the selected day's lane unfolds into one track
// per task, with names and totals, like the task history's day groups; the other days stay slim lanes for comparison.
// Under the lanes, the selected day's worklogs run newest first, with the gaps between them and the worklog actions.

let designScenarios: [DesignScenario] = [
    DesignScenario(name: "c-today", select: nil) { context in
        AnyView(DaysWindow(context: context, state: DaysState(dayIndex: 0)))
    },
    DesignScenario(name: "c-past-day", select: nil) { context in
        AnyView(DaysWindow(context: context, state: DaysState(dayIndex: 1, focusedEntry: overnightEntryID)))
    },
    DesignScenario(name: "c-today-minimum", chrome: .window(NSSize(width: 760, height: 480)), select: nil) { context in
        AnyView(DaysWindow(context: context, state: DaysState(dayIndex: 0)))
    },
    DesignScenario(name: "c-actions", select: nil) { context in
        AnyView(DaysWindow(context: context, state: DaysState(dayIndex: 0, focusedEntry: codeReviewEntryID)))
    },
    DesignScenario(name: "c-context-menu", select: nil) { context in
        AnyView(
            DaysWindow(
                context: context, state: DaysState(dayIndex: 0, focusedEntry: codeReviewEntryID, showsMenu: true)))
    },
]

// MARK: - State

/// What the mockup shows: the selected day, the selected worklog and whether its context menu is open.
private struct DaysState {
    var dayIndex: Int
    var focusedEntry: String?
    var showsMenu = false

    var day: OverviewDay { OverviewFixture.days[dayIndex] }
}

private let overnightEntryID = OverviewFixture.days[1].entries.first { entry in
    !OverviewFixture.calendar.isDate(entry.start, inSameDayAs: OverviewFixture.days[1].date)
}!.id
private let codeReviewEntryID = OverviewFixture.todayDay.entries.first { $0.taskID == "t2" }!.id

// MARK: - Layout constants

private enum Lanes {
    /// The lane label column: "Today", or the weekday and date.
    static let label: CGFloat = 72
    /// The lane total column.
    static let total: CGFloat = 60
    /// The selected day's combined track, and the bar of each of its task tracks.
    static let dayTrack: CGFloat = 18
    static let taskTrack: CGFloat = 6
    static let pastTrack: CGFloat = 12
    static let pastRow: CGFloat = 24
    static let compactTrack: CGFloat = 6
    static let compactRow: CGFloat = 15
    /// A gap needs this width before the lane outlines it and names its length.
    static let labeledGap: CGFloat = 30
    static let capWidth: CGFloat = 12
    static let minimumCap: CGFloat = 10
    static let needleOverhang: CGFloat = 4
    static let listRow: CGFloat = 30
    static let compactListRow: CGFloat = 26
    static let range: CGFloat = 104
    static let hatchStep: CGFloat = 5
    static let hatchLine: CGFloat = 1.5
    static let menuWidth: CGFloat = 232
    static let shadowRadius: CGFloat = 12
    static let shadowOpacity = 0.18
    /// Below this height the overview packs the lanes tighter, so today and its newest worklogs stay in view.
    static let compactHeight: CGFloat = 600
    static let markerDot = IconSize.marker * 0.8
}

// MARK: - Time

/// The fixture's "now" on the whole minute, so the totals match the sidebar and the pill.
private let now = Date(
    timeIntervalSinceReferenceDate: (OverviewFixture.now.timeIntervalSinceReferenceDate / 60).rounded(.down) * 60)

private func hours(_ date: Date, on day: OverviewDay) -> Double { date.timeIntervalSince(day.date) / 3600 }

/// The shared hour axis of every lane, from the earliest start to the latest end across the shown days, eight hours at
/// least. A worklog that crosses midnight doesn't stretch it: its part outside the axis ends in a cap at the lane edge.
private struct LaneAxis {
    let start: Double
    let end: Double

    static func covering(_ days: [OverviewDay]) -> LaneAxis {
        var low = 24.0
        var high = 0.0
        for day in days {
            for entry in day.entries {
                let startHour = hours(entry.start, on: day)
                let endHour = hours(entry.end ?? now, on: day)
                if startHour >= 0 { low = min(low, startHour) }
                if endHour <= 24 { high = max(high, endHour) }
            }
        }
        guard low < high else { return LaneAxis(start: 9, end: 17) }
        // Even hours at both ends, so the labels step by two hours from end to end.
        let start = (low / 2).rounded(.down) * 2
        return LaneAxis(start: start, end: max(start + 8, (high / 2).rounded(.up) * 2))
    }

    func position(_ hour: Double) -> Double { min(1, max(0, (hour - start) / (end - start))) }

    /// Every second hour from end to end.
    var labeled: [Int] { Array(stride(from: Int(start), through: Int(end), by: 2)) }
    var grid: [Int] { Array(labeled.dropFirst().dropLast()) }
}

private let axis = LaneAxis.covering(OverviewFixture.days)

// MARK: - Formatting

private func clock(_ date: Date) -> String {
    let formatter = DateFormatter()
    formatter.timeZone = OverviewFixture.calendar.timeZone
    formatter.dateFormat = "HH:mm"
    return formatter.string(from: date)
}

private func style() -> Date.FormatStyle { Date.FormatStyle(timeZone: OverviewFixture.calendar.timeZone) }
private func shortDay(_ date: Date) -> String { date.formatted(style().weekday(.abbreviated).day()) }
private func longDate(_ date: Date) -> String { date.formatted(style().day().month(.wide)) }
private func weekday(_ date: Date) -> String { date.formatted(style().weekday(.wide)) }

private func dayName(_ day: OverviewDay) -> String {
    if day.isToday { return "Today" }
    if day.date == OverviewFixture.days[1].date { return "Yesterday" }
    return weekday(day.date)
}

private func minutes(_ interval: TimeInterval) -> String {
    let total = Int(interval / 60)
    return total >= 60 ? String(format: "%d:%02d h", total / 60, total % 60) : "\(total) min"
}

private func shortMinutes(_ interval: TimeInterval) -> String {
    let total = Int(interval / 60)
    return total >= 60 ? String(format: "%d:%02d h", total / 60, total % 60) : "\(total)m"
}

private func duration(_ interval: TimeInterval) -> some View {
    DurationLabel(duration: DurationText(duration: interval))
}

/// The breaks between a day's worklogs, from five minutes up to four hours. A longer break is the night.
private func gaps(in day: OverviewDay) -> [(start: Date, end: Date)] {
    let sorted = day.entries.sorted { $0.start < $1.start }
    return zip(sorted, sorted.dropFirst()).compactMap { earlier, later in
        guard let end = earlier.end, (300..<4 * 3600).contains(later.start.timeIntervalSince(end)) else { return nil }
        return (end, later.start)
    }
}

// MARK: - Window

private struct DaysWindow: View {
    let context: DesignContext
    let state: DaysState
    @State private var visibility: NavigationSplitViewVisibility = .all

    var body: some View {
        NavigationSplitView(columnVisibility: $visibility) {
            DaysSidebar(availability: context.features.trackingAvailability)
                .navigationSplitViewColumnWidth(min: 280, ideal: 340, max: 480)
                .toolbar {
                    ToolbarItemGroup(placement: .automatic) {
                        Button {} label: { Label("Settings", systemImage: "gearshape") }
                        TrackerSidebarToolbar()
                    }
                }
        } detail: {
            DaysOverview(state: state)
                .frame(minWidth: 380)
                .toolbar {
                    ToolbarItem(placement: .principal) {
                        TrackingPillView()
                    }
                    .sharedBackgroundVisibility(.hidden)
                }
        }
        .navigationSplitViewStyle(.balanced)
        .toolbar(removing: .title)
        .navigationTitle("Days")
        .frame(minWidth: 760, minHeight: 480)
    }
}

// MARK: - Sidebar

/// The real sidebar's parts with "Days" as the first, selected row. The row takes the place of the Today summary, and
/// the Active and Archived switch moves into the tasks section's header.
private struct DaysSidebar: View {
    let availability: TrackingAvailability
    @Environment(TaskCatalogStore.self) private var catalog

    var body: some View {
        VStack(spacing: 0) {
            List(selection: .constant(Optional("days"))) {
                DaysDestinationRow()
                    .tag("days")
                    .listRowSeparator(.hidden)
                Section {
                    ForEach(catalog.visibleTasks) { task in
                        SidebarTaskRow(task: task).tag(task.id)
                    }
                } header: {
                    HStack {
                        Text("Tasks")
                        Spacer()
                        Picker("Tasks", selection: .constant(TaskTab.active)) {
                            ForEach(TaskTab.allCases) { tab in Text(tab.rawValue).tag(tab) }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .controlSize(.small)
                        .fixedSize()
                    }
                    .padding(.trailing, Spacing.small)
                }
            }
            .listStyle(.sidebar)
            Divider()
            ConnectionSummary()
        }
    }
}

/// The overview's row: today's total and its split by task, under a "Days" title with the shortcut.
private struct DaysDestinationRow: View {
    var body: some View {
        let today = OverviewFixture.todayDay
        let totals = today.totalsByTask(now: now)
        let sum = max(1, totals.reduce(0) { $0 + $1.duration })
        VStack(alignment: .leading, spacing: Spacing.xSmall) {
            HStack(alignment: .firstTextBaseline, spacing: Spacing.small) {
                Image(systemName: "calendar")
                    .foregroundStyle(Color.accentColor)
                    .frame(width: IconSize.regular)
                Text("Days")
                Spacer(minLength: Spacing.xSmall)
                Text("Today").font(TextRole.caption).foregroundStyle(.secondary)
                duration(today.total(now: now))
                    .font(TextRole.duration(.body))
                    .fontWeight(.semibold)
                    .lineLimit(1)
                    .fixedSize()
            }
            GeometryReader { proxy in
                HStack(spacing: Spacing.xxSmall) {
                    ForEach(totals, id: \.taskID) { total in
                        Capsule()
                            .fill(ColorRole.task(TaskColor.forTaskID(total.taskID)))
                            .frame(
                                width: max(
                                    Spacing.xSmall,
                                    (proxy.size.width - Spacing.xxSmall * CGFloat(totals.count - 1)) * total.duration
                                        / sum))
                    }
                }
            }
            .frame(height: Spacing.xSmall)
            .padding(.leading, IconSize.regular + Spacing.small)
        }
        .padding(.vertical, Spacing.xSmall)
        .help("Every task's worklogs by day (⌘0)")
    }
}

/// A task row as the real sidebar draws it: the color mark, the name, the last or running time and today's total.
private struct SidebarTaskRow: View {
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
                    .fixedSize()
            }
        }
    }
}

// MARK: - Overview

private struct DaysOverview: View {
    let state: DaysState
    @State private var height: CGFloat = 1000

    var body: some View {
        let compact = height < Lanes.compactHeight
        VStack(alignment: .leading, spacing: 0) {
            DaysHeader(day: state.day, compact: compact)
                .padding(.horizontal, Spacing.xLarge)
                .padding(.top, compact ? Spacing.small : Spacing.large)
                .padding(.bottom, compact ? Spacing.small : Spacing.medium)
            LaneStack(state: state, compact: compact)
                .padding(.horizontal, Spacing.xLarge)
                .padding(.bottom, compact ? Spacing.small : Spacing.medium)
                .zIndex(1)
            Divider()
            ScrollView {
                WorklogList(state: state, compact: compact)
                    .padding(.horizontal, Spacing.xLarge)
                    .padding(.vertical, compact ? Spacing.small : Spacing.medium)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
    }
}

/// The selected day's name, date and total, and the previous, Today and next buttons.
private struct DaysHeader: View {
    let day: OverviewDay
    let compact: Bool

    var body: some View {
        HStack(alignment: compact ? .center : .firstTextBaseline, spacing: Spacing.large) {
            if compact {
                HStack(alignment: .firstTextBaseline, spacing: Spacing.small) {
                    Text(dayName(day)).font(TextRole.sectionTitle)
                    subtitle.font(TextRole.detail).foregroundStyle(.secondary)
                }
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                VStack(alignment: .leading, spacing: Spacing.xxSmall) {
                    Text(dayName(day)).font(TextRole.display).lineLimit(1)
                    subtitle.font(TextRole.detail).foregroundStyle(.secondary).lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            DayStepper(isToday: day.isToday)
        }
    }

    private var subtitle: Text {
        let total = DurationLabel.text(DurationText(duration: day.total(now: now)))
            .font(TextRole.duration(.subheadline))
            .foregroundStyle(.primary)
        if compact {
            return Text("\(shortDay(day.date)) · \(total)")
        }
        let tasks = day.totalsByTask(now: now).count
        let date = day.isToday ? "\(weekday(day.date)), \(longDate(day.date))" : longDate(day.date)
        return Text("\(date) · \(total) on \(tasks) \(tasks == 1 ? "task" : "tasks")")
    }
}

/// Previous day, back to today, next day: the calendar apps' control.
private struct DayStepper: View {
    let isToday: Bool

    var body: some View {
        HStack(spacing: Spacing.xxSmall) {
            Button {} label: { Label("Previous day", systemImage: "chevron.left") }
                .help("Previous day (⌘[)")
            Button("Today") {}
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                .disabled(isToday)
                .help("Back to today (⌘T)")
            Button {} label: { Label("Next day", systemImage: "chevron.right") }
                .help("Next day (⌘])")
                .disabled(isToday)
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.icon(.large))
        .fixedSize()
    }
}

// MARK: - Lanes

/// The hour scale and one lane per day, newest on top. The selected day unfolds into its task tracks.
private struct LaneStack: View {
    let state: DaysState
    let compact: Bool

    var body: some View {
        VStack(spacing: 0) {
            LaneColumns {
                Color.clear.frame(height: 1)
            } track: {
                HourScale()
            } total: {
                Color.clear.frame(height: 1)
            }
            .padding(.bottom, Spacing.xxSmall)
            ForEach(Array(OverviewFixture.days.enumerated()), id: \.element.id) { index, day in
                if index == state.dayIndex {
                    SelectedLane(
                        day: day, focused: state.focusedEntry, showsMenu: state.showsMenu, compact: compact
                    )
                    .padding(.vertical, Spacing.xxSmall)
                    .zIndex(2)
                } else {
                    SlimLane(day: day, compact: compact)
                }
            }
        }
    }
}

/// The label, track and total columns that every lane and the hour scale share.
private struct LaneColumns<Label: View, Track: View, Total: View>: View {
    var alignment: VerticalAlignment = .center
    @ViewBuilder var label: () -> Label
    @ViewBuilder var track: () -> Track
    @ViewBuilder var total: () -> Total

    var body: some View {
        HStack(alignment: alignment, spacing: Spacing.small) {
            label().frame(width: Lanes.label, alignment: .leading)
            track().frame(maxWidth: .infinity)
            total().frame(width: Lanes.total, alignment: .trailing)
        }
    }
}

private struct HourScale: View {
    var body: some View {
        GeometryReader { proxy in
            ZStack {
                ForEach(axis.labeled, id: \.self) { hour in
                    let text = Text("\(hour)")
                        .font(TextRole.duration(.caption2))
                        .foregroundStyle(.tertiary)
                        .fixedSize()
                    if Double(hour) == axis.start {
                        text.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                    } else if Double(hour) == axis.end {
                        text.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
                    } else {
                        text.position(x: proxy.size.width * axis.position(Double(hour)), y: proxy.size.height / 2)
                    }
                }
            }
        }
        .frame(height: 14)
    }
}

/// One track on the shared axis: the hairlines, the worklogs' blocks, caps for the parts beyond the axis, and on
/// request the labeled gaps and the "now" needle. A selected worklog keeps full color and a ring; the others rest.
private struct LaneTrack: View {
    let day: OverviewDay
    let entries: [OverviewEntry]
    let height: CGFloat
    var focused: String?
    var showsGaps = false
    var dimmed = false
    /// A task track under the selected day: a hairline baseline instead of the track and the hour lines, and no needle.
    var quiet = false

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            ZStack(alignment: .leading) {
                if quiet {
                    Rectangle().fill(.quaternary).frame(height: BorderWidth.hairline)
                } else {
                    RoundedRectangle(cornerRadius: CornerRadius.small, style: .continuous)
                        .fill(.quinary)
                        .frame(height: height)
                }
                ForEach(quiet ? [] : axis.grid, id: \.self) { hour in
                    Rectangle()
                        .fill(.quaternary)
                        .frame(width: BorderWidth.hairline, height: height)
                        .offset(x: width * axis.position(Double(hour)))
                }
                if showsGaps {
                    ForEach(gaps(in: day), id: \.start) { gap in
                        let from = axis.position(hours(gap.start, on: day))
                        let to = axis.position(hours(gap.end, on: day))
                        if width * (to - from) >= Lanes.labeledGap {
                            GapMark(text: shortMinutes(gap.end.timeIntervalSince(gap.start)))
                                .frame(width: width * (to - from), height: height)
                                .offset(x: width * from)
                        }
                    }
                }
                ForEach(entries) { entry in
                    let startHour = hours(entry.start, on: day)
                    let endHour = hours(entry.end ?? now, on: day)
                    let from = axis.position(startHour)
                    let to = axis.position(endHour)
                    if to > from {
                        Block(
                            entry: entry, focused: entry.id == focused,
                            resting: dimmed || (focused != nil && entry.id != focused)
                        )
                        .frame(width: max(2, width * (to - from) - BorderWidth.hairline), height: height)
                        .offset(x: width * from)
                    }
                    if entry.isRunning && !quiet {
                        Capsule()
                            .fill(entry.color)
                            .frame(width: BorderWidth.needle, height: height + Lanes.needleOverhang * 2)
                            .offset(x: width * to)
                    }
                    if startHour < axis.start {
                        EdgeCap(
                            color: entry.color, leading: true, time: clock(entry.end ?? now), height: height,
                            focused: entry.id == focused)
                    }
                    if endHour > axis.end {
                        EdgeCap(
                            color: entry.color, leading: false, time: clock(entry.start), height: height,
                            focused: entry.id == focused)
                            .offset(x: width - Lanes.capWidth)
                    }
                }
            }
            .frame(maxHeight: .infinity)
        }
    }
}

private struct Block: View {
    let entry: OverviewEntry
    let focused: Bool
    let resting: Bool

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: CornerRadius.small, style: .continuous)
        Group {
            if entry.isRunning {
                Hatched(color: entry.color, shape: shape)
            } else {
                shape.fill(entry.color.opacity(resting ? Emphasis.restingBar : Emphasis.full))
            }
        }
        .opacity(resting && !entry.isRunning ? Emphasis.restingBar : Emphasis.full)
        .overlay {
            if focused {
                shape.inset(by: -BorderWidth.focus).strokeBorder(.primary, lineWidth: BorderWidth.focus)
            }
        }
        .help("\(entry.taskName), \(clock(entry.start)) – \(entry.end.map(clock) ?? "now")")
    }
}

private struct Hatched<S: InsettableShape>: View {
    let color: Color
    let shape: S

    var body: some View {
        shape.fill(color.opacity(Emphasis.runningFill))
            .overlay {
                Canvas { context, size in
                    var path = Path()
                    var x = -size.height
                    while x < size.width {
                        path.move(to: CGPoint(x: x, y: size.height))
                        path.addLine(to: CGPoint(x: x + size.height, y: 0))
                        x += Lanes.hatchStep
                    }
                    context.stroke(path, with: .color(color.opacity(Emphasis.halo)), lineWidth: Lanes.hatchLine)
                }
                .clipShape(shape)
            }
            .overlay { shape.strokeBorder(color, lineWidth: BorderWidth.hairline) }
    }
}

/// A gap in the selected day's track: a dashed outline with its length.
private struct GapMark: View {
    let text: String

    var body: some View {
        RoundedRectangle(cornerRadius: CornerRadius.small, style: .continuous)
            .strokeBorder(.tertiary, style: StrokeStyle(lineWidth: BorderWidth.hairline, dash: [3, 3]))
            .padding(.horizontal, Spacing.xxSmall)
            .overlay {
                Text(text)
                    .font(TextRole.duration(.caption2))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .fixedSize()
            }
    }
}

/// Marks the part of a worklog beyond the axis: a tab in the task color pointing out of the lane.
private struct EdgeCap: View {
    let color: Color
    let leading: Bool
    let time: String
    let height: CGFloat
    var focused = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: CornerRadius.small, style: .continuous)
        Image(systemName: leading ? "chevron.left" : "chevron.right")
            .font(TextRole.actionGlyph)
            .foregroundStyle(.white)
            .frame(width: Lanes.capWidth, height: max(height, Lanes.minimumCap))
            .background(color, in: shape)
            .overlay {
                if focused { shape.inset(by: -BorderWidth.focus).strokeBorder(.primary, lineWidth: BorderWidth.focus) }
            }
            .help(leading ? "Continues from the day before, until \(time)" : "From \(time), continues past midnight")
    }
}

/// The selected day: its combined track with the gaps, then one track per task, longest first, each named above its
/// bar with its total in the total column.
private struct SelectedLane: View {
    let day: OverviewDay
    let focused: String?
    let showsMenu: Bool
    let compact: Bool

    var body: some View {
        let totals = day.totalsByTask(now: now)
        // Three task tracks, two when compact; the rest fold into a "more" line that unfolds them.
        let limit = compact ? 2 : 3
        VStack(spacing: compact ? Spacing.xxSmall : Spacing.xSmall) {
            LaneColumns {
                VStack(alignment: .leading, spacing: 0) {
                    Text(dayName(day)).font(TextRole.heading).lineLimit(1)
                    if !compact {
                        Text(shortDay(day.date)).font(TextRole.caption).foregroundStyle(.secondary)
                    }
                }
            } track: {
                LaneTrack(
                    day: day, entries: day.entries, height: Lanes.dayTrack, focused: focused, showsGaps: true
                )
                .frame(height: Lanes.dayTrack + Lanes.needleOverhang * 2)
                .overlay(alignment: .topLeading) { menu }
            } total: {
                duration(day.total(now: now))
                    .font(TextRole.duration(.body))
                    .fontWeight(.semibold)
                    .lineLimit(1)
            }
            .zIndex(1)
            if day.entries.isEmpty {
                Text("Nothing tracked on this day")
                    .font(TextRole.caption)
                    .foregroundStyle(.secondary)
            }
            VStack(spacing: compact ? Spacing.xxSmall : Spacing.xSmall) {
                ForEach(totals.prefix(limit), id: \.taskID) { total in
                    TaskTrackRow(day: day, total: total, focused: focused)
                }
                if totals.count > limit {
                    LaneColumns {
                        Color.clear.frame(height: 1)
                    } track: {
                        Button {} label: {
                            Label(
                                "\(totals.count - limit) more \(totals.count - limit == 1 ? "task" : "tasks")",
                                systemImage: "chevron.down")
                        }
                        .buttonStyle(.plain)
                        .font(TextRole.caption)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .help(totals.dropFirst(limit).map(\.taskName).joined(separator: ", "))
                    } total: {
                        duration(totals.dropFirst(limit).reduce(0) { $0 + $1.duration })
                            .font(TextRole.duration(.caption))
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .padding(.top, Spacing.xxSmall)
        }
        .padding(Spacing.small)
        .background(.quinary, in: RoundedRectangle(cornerRadius: CornerRadius.medium, style: .continuous))
        .padding(.horizontal, -Spacing.small)
    }

    @ViewBuilder private var menu: some View {
        if showsMenu, let entry = day.entries.first(where: { $0.id == focused }) {
            GeometryReader { proxy in
                WorklogMenu(entry: entry)
                    .frame(width: Lanes.menuWidth)
                    .offset(
                        x: min(
                            proxy.size.width * axis.position(hours(entry.start, on: day)) + Spacing.medium,
                            proxy.size.width - Lanes.menuWidth),
                        y: proxy.size.height - Spacing.xSmall)
            }
        }
    }
}

/// One task's track under the selected day: its name, its worklogs on a hairline, and its total, all quieter than the
/// combined track above.
private struct TaskTrackRow: View {
    let day: OverviewDay
    let total: (taskID: String, taskName: String, duration: TimeInterval)
    let focused: String?

    var body: some View {
        let entries = day.entries.filter { $0.taskID == total.taskID }
        let running = entries.contains(where: \.isRunning)
        let color = ColorRole.task(TaskColor.forTaskID(total.taskID))
        LaneColumns(alignment: .bottom) {
            Color.clear.frame(height: 1)
        } track: {
            VStack(alignment: .leading, spacing: 0) {
                Text(total.taskName)
                    .font(TextRole.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                LaneTrack(day: day, entries: entries, height: Lanes.taskTrack, focused: focused, quiet: true)
                    .frame(height: Lanes.minimumCap)
            }
        } total: {
            duration(total.duration)
                .font(TextRole.duration(.caption))
                .fontWeight(running ? .semibold : .regular)
                .foregroundStyle(running ? color : .secondary)
                .lineLimit(1)
        }
    }
}

/// A day that isn't selected: a slim track, its label and its total. A click selects it.
private struct SlimLane: View {
    let day: OverviewDay
    let compact: Bool

    var body: some View {
        LaneColumns {
            Text(day.isToday ? "Today" : day.date == OverviewFixture.days[1].date ? "Yesterday" : shortDay(day.date))
                .font(compact ? TextRole.caption : TextRole.detail)
                .foregroundStyle(day.isToday ? .primary : .secondary)
                .lineLimit(1)
        } track: {
            ZStack {
                LaneTrack(
                    day: day, entries: day.entries, height: compact ? Lanes.compactTrack : Lanes.pastTrack,
                    dimmed: true)
                if day.entries.isEmpty && !compact {
                    Text("Nothing tracked")
                        .font(TextRole.caption)
                        .foregroundStyle(.tertiary)
                }
            }
            .frame(height: compact ? Lanes.compactRow : Lanes.pastRow)
        } total: {
            Group {
                if day.entries.isEmpty {
                    Text("–")
                } else {
                    duration(day.total(now: now))
                }
            }
            .font(compact ? TextRole.duration(.caption) : TextRole.duration(.callout))
            .foregroundStyle(.secondary)
            .lineLimit(1)
        }
    }
}

// MARK: - Worklogs of the selected day

/// The selected day's worklogs, newest first like the task history, with the gaps between them. The selected row
/// shows the worklog's actions as buttons; every row has them in its context menu.
private struct WorklogList: View {
    let state: DaysState
    let compact: Bool

    var body: some View {
        let day = state.day
        let sorted = day.entries.sorted { $0.start > $1.start }
        let dayGaps = gaps(in: day)
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Worklogs")
                    .font(TextRole.captionEmphasis)
                    .foregroundStyle(.secondary)
                    .textCase(.uppercase)
                Spacer()
            }
            .padding(.bottom, Spacing.xSmall)
            if sorted.isEmpty {
                Label("Nothing tracked on this day", systemImage: "clock")
                    .foregroundStyle(.secondary)
            }
            ForEach(sorted) { entry in
                OverviewWorklogRow(
                    entry: entry, day: day, selected: entry.id == state.focusedEntry, showsActions: !state.showsMenu,
                    compact: compact)
                if let gap = dayGaps.first(where: { $0.end == entry.start }) {
                    GapRow(gap: gap)
                }
            }
            Text("↑↓ select a worklog · ↩ edit times · ⌫ delete · ⌘[ ⌘] change day")
                .font(TextRole.caption)
                .foregroundStyle(.tertiary)
                .padding(.top, Spacing.medium)
        }
    }
}

/// One worklog: its times, task and duration. Selected, it shows Edit times, Split, Move and Delete.
private struct OverviewWorklogRow: View {
    let entry: OverviewEntry
    let day: OverviewDay
    let selected: Bool
    let showsActions: Bool
    let compact: Bool

    var body: some View {
        let crossesIn = !OverviewFixture.calendar.isDate(entry.start, inSameDayAs: day.date)
        let crossesOut = entry.end.map { !OverviewFixture.calendar.isDate($0, inSameDayAs: day.date) } ?? false
        let partOnDay = min(entry.end ?? now, day.date.addingTimeInterval(24 * 3600))
            .timeIntervalSince(max(entry.start, day.date))
        HStack(spacing: Spacing.small) {
            Text("\(clock(entry.start)) – \(entry.end.map(clock) ?? "now")")
                .monospacedDigit()
                .fontWeight(entry.isRunning ? .semibold : .regular)
                .foregroundStyle(entry.isRunning ? entry.color : .primary)
                .frame(width: Lanes.range, alignment: .leading)
            Circle().fill(entry.color).frame(width: Lanes.markerDot, height: Lanes.markerDot)
            VStack(alignment: .leading, spacing: 0) {
                Text(entry.taskName).lineLimit(1).truncationMode(.tail)
                if crossesIn || crossesOut {
                    Text(
                        crossesIn
                            ? "Started \(weekday(entry.start)) · \(DurationText(duration: partOnDay).hoursAndMinutes) on this day"
                            : "Ends \(weekday(entry.end!))"
                    )
                    .font(TextRole.caption)
                    .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if selected && showsActions {
                WorklogActionButtons(isRunning: entry.isRunning)
            }
            duration(entry.duration(now: now))
                .font(TextRole.duration(.body))
                .fontWeight(entry.isRunning ? .semibold : .regular)
                .foregroundStyle(entry.isRunning ? entry.color : .primary)
                .frame(width: Lanes.total, alignment: .trailing)
        }
        .frame(minHeight: compact ? Lanes.compactListRow : Lanes.listRow)
        .background {
            RoundedRectangle(cornerRadius: CornerRadius.small, style: .continuous)
                .fill(selected ? AnyShapeStyle(entry.color.opacity(Emphasis.hoverTint)) : AnyShapeStyle(.clear))
                .padding(.horizontal, -Spacing.small)
        }
    }
}

/// Edit times, Split, Move and Delete as compact icon buttons. A running worklog can't be deleted.
private struct WorklogActionButtons: View {
    let isRunning: Bool

    var body: some View {
        HStack(spacing: Spacing.xxSmall) {
            Button {} label: { Label("Edit times", systemImage: "clock.arrow.circlepath") }
                .help("Edit times (↩)")
            Button {} label: { Label("Split", systemImage: "scissors") }
                .help("Split")
            Button {} label: { Label("Move to task", systemImage: "arrow.turn.up.right") }
                .help("Move to task")
            Button(role: .destructive) {} label: { Label("Delete", systemImage: "trash") }
                .help("Delete (⌫)")
                .disabled(isRunning)
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.icon(.compact))
        .foregroundStyle(.secondary)
    }
}

private struct GapRow: View {
    let gap: (start: Date, end: Date)

    var body: some View {
        HStack(spacing: Spacing.small) {
            Text("\(clock(gap.start)) – \(clock(gap.end))")
                .monospacedDigit()
                .frame(width: Lanes.range, alignment: .leading)
            Rectangle()
                .fill(.quaternary)
                .frame(height: BorderWidth.hairline)
            Text("Gap \(minutes(gap.end.timeIntervalSince(gap.start)))")
                .fixedSize()
        }
        .font(TextRole.caption)
        .foregroundStyle(.tertiary)
        .frame(minHeight: Lanes.compactListRow * 0.8)
    }
}

// MARK: - Context menu, drawn statically

/// The worklog's context menu as macOS draws it, for the mockup: the history rows' actions and Show Task.
private struct WorklogMenu: View {
    let entry: OverviewEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: Spacing.small) {
                Circle().fill(entry.color).frame(width: Lanes.markerDot, height: Lanes.markerDot)
                Text("\(entry.taskName) · \(clock(entry.start)) – \(entry.end.map(clock) ?? "now")")
                    .lineLimit(1)
            }
            .font(TextRole.caption)
            .foregroundStyle(.secondary)
            .padding(.horizontal, Spacing.small)
            .padding(.vertical, Spacing.xSmall)
            item("Edit Times…", shortcut: "↩", highlighted: true)
            item("Split…", shortcut: nil)
            item("Move to Task…", shortcut: nil)
            Divider().padding(.vertical, Spacing.xSmall).padding(.horizontal, Spacing.small)
            item("Show Task", shortcut: nil)
            Divider().padding(.vertical, Spacing.xSmall).padding(.horizontal, Spacing.small)
            item("Delete…", shortcut: "⌫")
        }
        .padding(Spacing.xSmall)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: CornerRadius.medium, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: CornerRadius.medium, style: .continuous)
                .strokeBorder(.quaternary, lineWidth: BorderWidth.hairline)
        }
        .shadow(color: .black.opacity(Lanes.shadowOpacity), radius: Lanes.shadowRadius, y: Spacing.xSmall)
    }

    private func item(_ title: String, shortcut: String?, highlighted: Bool = false) -> some View {
        HStack {
            Text(title)
            Spacer()
            if let shortcut { Text(shortcut).foregroundStyle(highlighted ? .white : .secondary) }
        }
        .font(TextRole.body)
        .foregroundStyle(highlighted ? .white : .primary)
        .padding(.horizontal, Spacing.small)
        .padding(.vertical, Spacing.xSmall)
        .background {
            RoundedRectangle(cornerRadius: CornerRadius.small, style: .continuous)
                .fill(highlighted ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.clear))
        }
    }
}
