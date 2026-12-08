import SwiftUI
import TrackerClient

// Design B: the day journal. A main-window destination that lists one day's worklogs as a ledger, with the gaps
// between them as quiet rows of their own, a strip of the whole day above it, totals per task beside it, and the last
// seven days along the top. The sidebar's "Day journal" row (⌘J) opens it; ← and → step through the days.
//
// The week strip carries each day's total, so the journal header doesn't repeat it. The sidebar keeps its live
// "Today" total, which matches the Today cell on purpose: one is the running clock, the other a day in the week.

let designScenarios: [DesignScenario] = [
    DesignScenario(name: "b-today", select: nil) { context in
        AnyView(JournalWindow(context: context, day: OverviewFixture.days[0]))
    },
    DesignScenario(name: "b-past-day", select: nil) { context in
        AnyView(JournalWindow(context: context, day: OverviewFixture.days[1]))
    },
    DesignScenario(name: "b-today-minimum", chrome: .window(NSSize(width: 760, height: 480)), select: nil) { context in
        AnyView(JournalWindow(context: context, day: OverviewFixture.days[0]))
    },
    DesignScenario(name: "b-actions", select: nil) { context in
        AnyView(
            JournalWindow(
                context: context, day: OverviewFixture.days[0],
                focus: JournalFocus(entryID: OverviewFixture.today[4].id, showsMenu: true)))
    },
]

// MARK: - Layout constants

private enum JournalLayout {
    static let gutter = Spacing.xLarge
    static let maxWidth: CGFloat = 860
    static let rangeColumn: CGFloat = 112
    static let durationColumn: CGFloat = 64
    static let rowHeight: CGFloat = 36
    static let gapRowHeight: CGFloat = 26
    static let totalsWidth: CGFloat = 220
    static let ledgerMinWidth: CGFloat = 400
    static let stripHeight: CGFloat = 48
    /// The narrowest segment that names its task inside it.
    static let labeledSegmentWidth: CGFloat = 36
    /// How far a highlighted segment reaches above and below the strip, each.
    static let stripLift: CGFloat = 3
    static let edgeMarkerWidth: CGFloat = 14
    static let dayBarHeight: CGFloat = 6
    static let shareBarHeight: CGFloat = 4
    static let taskStripe: CGFloat = 3
    /// A gap longer than this is time off, such as the night, not a break in the day.
    static let offThreshold: TimeInterval = 3 * 3600
    static let minimumGap: TimeInterval = 60
    static let minimumAxisHours = 8
    static let menuWidth: CGFloat = 220
}

private struct JournalFocus {
    let entryID: String
    let showsMenu: Bool
}

// MARK: - Window

private struct JournalWindow: View {
    let context: DesignContext
    let day: OverviewDay
    var focus: JournalFocus? = nil
    @State private var columnVisibility: NavigationSplitViewVisibility = .all

    var body: some View {
        TrackerSplitLayout(columnVisibility: $columnVisibility) {
            JournalSidebar()
            .toolbar {
                ToolbarItemGroup(placement: .automatic) {
                    Button {} label: { Label("Settings", systemImage: "gearshape") }
                    TrackerSidebarToolbar()
                }
            }
        } detail: {
            DayJournal(day: day, focus: focus)
                .toolbar {
                    ToolbarItem(placement: .principal) { TrackingPillView() }
                        .sharedBackgroundVisibility(.hidden)
                }
        }
        .toolbar(removing: .title)
        .navigationTitle("Day journal")
        .frame(minWidth: 760, minHeight: 480)
    }
}

/// The real sidebar with one more row: "Day journal" sits in the list above the tasks and shares their selection, so
/// while the journal shows no task is selected, and a click on a task leaves the journal. The mockup copies the
/// sidebar because the real catalog always keeps a task selected; the feature would make the journal a selection
/// value next to the task IDs.
private struct JournalSidebar: View {
    @Environment(TaskCatalogStore.self) private var catalog
    @State private var selection: String? = JournalSidebar.journalID

    static let journalID = "day-journal"

    var body: some View {
        VStack(spacing: 0) {
            // The mockup stacks the rows by hand so it also draws while the screen is locked; the app keeps its List.
            ScrollView {
                VStack(spacing: Spacing.xxSmall) {
                    TodayJournalRow()
                        .sidebarRow(selected: selection == Self.journalID)
                    Picker("Tasks", selection: .constant(catalog.tab)) {
                        ForEach(TaskTab.allCases) { tab in Text(tab.rawValue).tag(tab) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                    .padding(.vertical, Spacing.small)
                    ForEach(catalog.visibleTasks) { task in
                        JournalSidebarTaskRow(task: task)
                            .sidebarRow(selected: selection == task.id)
                    }
                }
                .padding(.horizontal, Spacing.small)
                .padding(.bottom, Spacing.small)
            }
            Divider()
            ConnectionSummary()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

extension View {
    /// A sidebar row's insets and its selection, drawn like the list's selected row.
    fileprivate func sidebarRow(selected: Bool) -> some View {
        padding(.horizontal, Spacing.small)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                RoundedRectangle(cornerRadius: CornerRadius.medium, style: .continuous)
                    .fill(selected ? AnyShapeStyle(.quaternary) : AnyShapeStyle(.clear))
            }
    }
}

/// Today's summary as the sidebar's first row: today's total, the bar that splits it by task, and the way into the
/// journal. Selecting it, or ⌘J, opens the journal on today; it replaces the summary that sat above the list.
private struct TodayJournalRow: View {
    @Environment(DailyTotalsStore.self) private var dailyTotals

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.small) {
            HStack(alignment: .firstTextBaseline, spacing: Spacing.small) {
                Text("Today")
                    .font(TextRole.heading)
                    .foregroundStyle(.secondary)
                if let total = dailyTotals.dayTotal, total > 0 {
                    DurationLabel(duration: DurationText(duration: total))
                        .font(TextRole.dayTotal)
                        .lineLimit(1)
                }
                Spacer(minLength: Spacing.xSmall)
            }
            TodayShareBar(shares: dailyTotals.shares)
            HStack(spacing: Spacing.xSmall) {
                Image(systemName: "list.bullet.rectangle.portrait")
                    .foregroundStyle(Color.accentColor)
                Text("Day journal")
                Spacer(minLength: Spacing.xSmall)
                Text("⌘J").foregroundStyle(.tertiary)
            }
            .font(TextRole.caption)
            .foregroundStyle(.secondary)
        }
        .padding(.vertical, Spacing.small)
        .padding(.horizontal, Spacing.xSmall)
    }
}

/// The sidebar's split bar: one segment per task with time today, as wide as its share.
private struct TodayShareBar: View {
    let shares: [DailyTotalShare]

    var body: some View {
        GeometryReader { proxy in
            let gaps = Spacing.xxSmall * CGFloat(max(0, shares.count - 1))
            HStack(spacing: Spacing.xxSmall) {
                ForEach(shares) { share in
                    RoundedRectangle(cornerRadius: CornerRadius.small, style: .continuous)
                        .fill(taskColor(share.taskID))
                        .frame(width: max(BorderWidth.halo, (proxy.size.width - gaps) * share.fraction))
                }
            }
        }
        .frame(height: JournalLayout.shareBarHeight * 2)
    }
}

/// A copy of the sidebar's task row: the color mark, the name, when it last ran, and today's total.
private struct JournalSidebarTaskRow: View {
    let task: TaskItem
    @Environment(TrackingStore.self) private var tracking
    @Environment(DailyTotalsStore.self) private var dailyTotals

    var body: some View {
        let isRunning = tracking.active?.taskId == task.id
        let total = dailyTotals.taskTotal(taskID: task.id)
        HStack(spacing: Spacing.small) {
            TaskIndicatorView(taskID: task.id, isRunning: isRunning, hasTimeToday: total.content?.hasTime == true)
            VStack(alignment: .leading, spacing: Spacing.xxSmall) {
                Text(task.name)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Group {
                    if let active = tracking.active, active.taskId == task.id {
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
            if let content = total.content, let seconds = content.shownSeconds(isRunning: isRunning) {
                DurationLabel(duration: DurationText(seconds: seconds))
                    .font(TextRole.duration())
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
        }
    }
}

// MARK: - Detail

/// The week, the day's header and strip stay put; the ledger scrolls under them. Today opens scrolled to its end, so
/// the running worklog shows in a short window.
private struct DayJournal: View {
    let day: OverviewDay
    let focus: JournalFocus?

    var body: some View {
        let ledger = DayLedger(day: day)
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: Spacing.medium) {
                WeekStrip(selected: day)
                DayHeader(day: day, ledger: ledger)
                DayStrip(day: day, highlightedID: focus?.entryID)
            }
            .padding(.horizontal, JournalLayout.gutter)
            .padding(.top, Spacing.xSmall)
            .padding(.bottom, Spacing.medium)
            .journalColumn()
            Divider()
            ScrollView {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .top, spacing: Spacing.xLarge) {
                        LedgerList(day: day, ledger: ledger, focus: focus)
                            .frame(
                                minWidth: JournalLayout.ledgerMinWidth, idealWidth: JournalLayout.ledgerMinWidth,
                                maxWidth: .infinity)
                        TaskTotals(day: day, ledger: ledger)
                            .frame(width: JournalLayout.totalsWidth)
                    }
                    // A narrow window keeps the ledger first and folds the totals into one line of chips.
                    VStack(alignment: .leading, spacing: Spacing.medium) {
                        TaskTotalChips(day: day, ledger: ledger)
                        LedgerList(day: day, ledger: ledger, focus: focus)
                    }
                }
                .padding(.horizontal, JournalLayout.gutter)
                .padding(.vertical, Spacing.medium)
                .journalColumn()
            }
            // Short content stays at the top; a long day opens at its end, where the running worklog is.
            .defaultScrollAnchor(.top, for: .alignment)
            .defaultScrollAnchor(day.isToday ? .bottom : .top, for: .initialOffset)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}

extension View {
    fileprivate func journalColumn() -> some View {
        frame(maxWidth: JournalLayout.maxWidth, alignment: .leading)
            .frame(maxWidth: .infinity)
    }
}

// MARK: - Ledger model

/// The day's worklogs in start order, with the gaps between them.
private struct DayLedger {
    enum Line: Identifiable {
        case worklog(OverviewEntry)
        case gap(start: Date, end: Date)

        var id: String {
            switch self {
            case .worklog(let entry): return entry.id
            case .gap(let start, _): return "gap-\(start.timeIntervalSince1970)"
            }
        }
    }

    let lines: [Line]
    let gapTotal: TimeInterval
    let gapCount: Int

    init(day: OverviewDay) {
        let entries = day.entries.sorted { $0.start < $1.start }
        var lines: [Line] = []
        var gapTotal: TimeInterval = 0
        var gapCount = 0
        var previousEnd: Date?
        for entry in entries {
            if let previousEnd, entry.start.timeIntervalSince(previousEnd) >= JournalLayout.minimumGap {
                lines.append(.gap(start: previousEnd, end: entry.start))
                let length = entry.start.timeIntervalSince(previousEnd)
                if length < JournalLayout.offThreshold {
                    gapTotal += length
                    gapCount += 1
                }
            }
            lines.append(.worklog(entry))
            previousEnd = max(previousEnd ?? entry.start, entry.end ?? journalNow)
        }
        self.lines = lines
        self.gapTotal = gapTotal
        self.gapCount = gapCount
    }
}

/// The fixture's moment, on the whole minute like the real stores' clock.
private let journalNow = Date(
    timeIntervalSinceReferenceDate: (OverviewFixture.now.timeIntervalSinceReferenceDate / 60).rounded(.down) * 60)

private func clock(_ date: Date) -> String {
    date.formatted(date: .omitted, time: .shortened)
}

private func shortDuration(_ interval: TimeInterval) -> String {
    let minutes = Int(interval / 60)
    return String(format: "%d:%02d", minutes / 60, minutes % 60)
}

private func dayEnd(_ day: OverviewDay) -> Date {
    OverviewFixture.calendar.date(byAdding: .day, value: 1, to: day.date)!
}

/// Wall-clock hours of `date` on `day`, clamped to the day.
private func hours(_ date: Date, on day: OverviewDay) -> Double {
    min(24, max(0, date.timeIntervalSince(day.date) / 3600))
}

private func taskColor(_ taskID: String) -> Color {
    ColorRole.task(TaskColor.forTaskID(taskID))
}

// MARK: - Week strip

/// The last seven days, oldest first. Each cell shows the weekday, the total, and one bar split by task whose length
/// compares the day with the longest of the week. The selected day is tinted; the chevrons and ← → step one day.
private struct WeekStrip: View {
    let selected: OverviewDay

    var body: some View {
        let longest = OverviewFixture.days.map { $0.total(now: journalNow) }.max() ?? 1
        HStack(spacing: Spacing.xxSmall) {
            stepButton("chevron.left", help: "Previous day (←)")
            HStack(spacing: Spacing.xxSmall) {
                ForEach(OverviewFixture.days.reversed()) { day in
                    WeekDayCell(day: day, longest: longest, isSelected: day.id == selected.id)
                }
            }
            stepButton("chevron.right", help: "Next day (→)")
                .disabled(selected.isToday)
        }
    }

    private func stepButton(_ symbol: String, help: String) -> some View {
        Button {} label: {
            Image(systemName: symbol)
                .font(TextRole.statusGlyph)
                .frame(width: IconSize.regular, height: IconSize.button)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .help(help)
    }
}

private struct WeekDayCell: View {
    let day: OverviewDay
    let longest: TimeInterval
    let isSelected: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.xSmall) {
            // A narrow cell drops the date, then puts the total under the weekday.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: Spacing.xSmall) {
                    weekday
                    if !day.isToday { date }
                    Spacer(minLength: Spacing.xSmall)
                    total
                }
                HStack(spacing: Spacing.xSmall) {
                    weekday
                    Spacer(minLength: Spacing.xxSmall)
                    total
                }
                VStack(alignment: .leading, spacing: 0) {
                    weekday
                    total
                }
            }
            .lineLimit(1)
            DayShareBar(day: day, longest: longest)
        }
        .padding(.horizontal, Spacing.small)
        .padding(.vertical, Spacing.small)
        .frame(maxWidth: .infinity)
        .background {
            RoundedRectangle(cornerRadius: CornerRadius.medium, style: .continuous)
                .fill(isSelected ? AnyShapeStyle(Color.accentColor.opacity(Emphasis.restingTint)) : AnyShapeStyle(.clear))
        }
        .overlay {
            RoundedRectangle(cornerRadius: CornerRadius.medium, style: .continuous)
                .strokeBorder(
                    isSelected ? AnyShapeStyle(Color.accentColor.opacity(Emphasis.halo)) : AnyShapeStyle(.clear),
                    lineWidth: BorderWidth.hairline)
        }
    }

    private var weekday: some View {
        Text(day.isToday ? "Today" : day.date.formatted(.dateTime.weekday(.abbreviated)))
            .font(TextRole.captionEmphasis)
            .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
            .fixedSize()
    }

    private var date: some View {
        Text(day.date.formatted(.dateTime.day()))
            .font(TextRole.caption)
            .monospacedDigit()
            .foregroundStyle(.tertiary)
            .fixedSize()
    }

    @ViewBuilder private var total: some View {
        let total = day.total(now: journalNow)
        Group {
            if total > 0 {
                Text(shortDuration(total)).foregroundStyle(.primary)
            } else {
                Text("–").foregroundStyle(.tertiary)
            }
        }
        .font(TextRole.duration(.callout))
        .fontWeight(isSelected ? .semibold : .regular)
        .fixedSize()
    }
}

/// One bar per day: as long as the day's total against the week's longest day, split by task, longest first, like the
/// sidebar's today bar.
private struct DayShareBar: View {
    let day: OverviewDay
    let longest: TimeInterval

    var body: some View {
        GeometryReader { proxy in
            let total = day.total(now: journalNow)
            let width = proxy.size.width * (longest > 0 ? total / longest : 0)
            ZStack(alignment: .leading) {
                Capsule().fill(.quinary)
                HStack(spacing: BorderWidth.hairline) {
                    ForEach(day.totalsByTask(now: journalNow), id: \.taskID) { share in
                        Rectangle()
                            .fill(taskColor(share.taskID))
                            .frame(width: max(BorderWidth.hairline, width * share.duration / max(total, 1)))
                    }
                }
                .frame(width: width, alignment: .leading)
                .clipShape(Capsule())
            }
        }
        .frame(height: JournalLayout.dayBarHeight)
        .accessibilityHidden(true)
    }
}

// MARK: - Header

/// The day's name and date, and when the day ran with its gaps. The total sits in the week strip's selected cell.
private struct DayHeader: View {
    let day: OverviewDay
    let ledger: DayLedger

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Spacing.small) {
            Text(title)
                .font(TextRole.display)
                .lineLimit(1)
                .fixedSize()
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: Spacing.small) {
                    Text(date).foregroundStyle(.secondary)
                    Spacer(minLength: Spacing.medium)
                    Text(summary).foregroundStyle(.secondary)
                }
                HStack(alignment: .firstTextBaseline) {
                    Spacer(minLength: Spacing.small)
                    Text(summary).foregroundStyle(.secondary)
                }
            }
            .font(TextRole.detail)
            .monospacedDigit()
            .lineLimit(1)
        }
    }

    private var title: String {
        if day.isToday { return "Today" }
        if OverviewFixture.calendar.date(byAdding: .day, value: 1, to: day.date) == OverviewFixture.days[0].date {
            return "Yesterday"
        }
        return day.date.formatted(.dateTime.weekday(.wide))
    }

    private var date: String {
        day.date.formatted(.dateTime.weekday(.wide).day().month(.wide))
    }

    private var summary: String {
        let own = day.entries.filter { $0.start >= day.date }
        guard let first = own.map(\.start).min() else { return "Nothing tracked" }
        let last = day.entries.contains { $0.isRunning } ? "now" : clock(day.entries.compactMap(\.end).max()!)
        let gaps = ledger.gapCount == 0
            ? "no gaps"
            : "\(shortDuration(ledger.gapTotal)) in \(ledger.gapCount) gap\(ledger.gapCount == 1 ? "" : "s")"
        return "\(clock(first)) – \(last) · \(gaps)"
    }
}

// MARK: - Day strip

/// The hours the strip spans: the day's own work, rounded out to whole hours and at least eight hours wide. A worklog
/// that began the day before doesn't stretch it to midnight; the strip marks it at its leading edge instead.
private struct JournalAxis {
    let startHour: Int
    let endHour: Int

    init(day: OverviewDay) {
        let own = day.entries.filter { $0.start >= day.date }
        let starts = own.map { hours($0.start, on: day) }
        let ends = own.map { hours($0.end ?? journalNow, on: day) }
        var low = Int((starts.min() ?? 9).rounded(.down))
        var high = Int((ends.max() ?? 17).rounded(.up))
        if high - low < JournalLayout.minimumAxisHours {
            high = min(24, low + JournalLayout.minimumAxisHours)
            low = high - JournalLayout.minimumAxisHours
        }
        startHour = low
        endHour = high
    }

    func position(_ hour: Double) -> Double {
        min(1, max(0, (hour - Double(startHour)) / Double(endHour - startHour)))
    }

    var labeledHours: [Int] {
        let span = endHour - startHour
        let step = span <= 10 ? 1 : span <= 15 ? 2 : 3
        return Array(stride(from: startHour, through: endHour, by: step))
    }
}

/// The whole day at a glance: each worklog in its task color on one track, the gaps as the empty track between them,
/// and the "now" needle on today. The ledger's hovered or selected worklog stands out and the others step back;
/// hovering a segment does the same for its ledger line.
private struct DayStrip: View {
    let day: OverviewDay
    let highlightedID: String?

    var body: some View {
        let axis = JournalAxis(day: day)
        let carried = day.entries.filter { $0.start < day.date }
        let own = day.entries.filter { $0.start >= day.date }
        VStack(spacing: Spacing.xSmall) {
            GeometryReader { proxy in
                let width = proxy.size.width
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: CornerRadius.small, style: .continuous)
                        .fill(.quinary)
                    ForEach(axis.labeledHours.dropFirst().dropLast(), id: \.self) { hour in
                        Rectangle()
                            .fill(.quaternary)
                            .frame(width: BorderWidth.hairline)
                            .offset(x: width * axis.position(Double(hour)))
                    }
                    ForEach(own) { entry in
                        let from = axis.position(hours(entry.start, on: day))
                        let to = axis.position(hours(entry.end ?? journalNow, on: day))
                        let isHighlighted = entry.id == highlightedID
                        let segmentWidth = max(BorderWidth.needle, width * (to - from) - BorderWidth.hairline)
                        StripSegment(
                            entry: entry, day: day, isHighlighted: isHighlighted,
                            showsLabel: segmentWidth >= JournalLayout.labeledSegmentWidth)
                            .frame(width: segmentWidth)
                            .padding(.vertical, isHighlighted ? -JournalLayout.stripLift : 0)
                            .opacity(highlightedID == nil || isHighlighted ? Emphasis.full : Emphasis.disabled)
                            .offset(x: width * from)
                            .zIndex(isHighlighted ? 1 : 0)
                    }
                    ForEach(carried) { entry in
                        EdgeMarker(color: entry.color)
                            .opacity(highlightedID == nil || entry.id == highlightedID ? Emphasis.full : Emphasis.disabled)
                            .help("\(entry.taskName) from \(entry.start.formatted(.dateTime.weekday(.wide)))")
                    }
                    if day.isToday {
                        let now = axis.position(hours(journalNow, on: day))
                        Capsule()
                            .fill(Color.primary)
                            .frame(width: BorderWidth.needle)
                            .padding(.vertical, -Spacing.xSmall)
                            .offset(x: width * now - BorderWidth.needle / 2)
                            .zIndex(2)
                    }
                }
            }
            .frame(height: JournalLayout.stripHeight)
            HourScale(
                axis: axis, nowHour: day.isToday ? hours(journalNow, on: day) : nil,
                carriedFrom: carried.first.map { $0.start.formatted(.dateTime.weekday(.abbreviated)) })
        }
        .accessibilityHidden(true)
    }
}

/// A worklog that began the day before, as a notch at the strip's leading edge.
private struct EdgeMarker: View {
    let color: Color

    var body: some View {
        UnevenRoundedRectangle(
            topLeadingRadius: CornerRadius.small, bottomLeadingRadius: CornerRadius.small, style: .continuous
        )
        .fill(color)
        .overlay {
            Image(systemName: "chevron.left")
                .font(TextRole.actionGlyph)
                .foregroundStyle(.white)
        }
        .frame(width: JournalLayout.edgeMarkerWidth)
    }
}

/// One worklog on the strip. A finished one is filled with its task color, a running one hatched. A segment wide
/// enough names its task and duration inside it.
private struct StripSegment: View {
    let entry: OverviewEntry
    let day: OverviewDay
    let isHighlighted: Bool
    let showsLabel: Bool
    var body: some View {
        let color = entry.color
        let shape = RoundedRectangle(cornerRadius: CornerRadius.small, style: .continuous)
        ZStack(alignment: .leading) {
            if entry.isRunning {
                shape.fill(color.opacity(Emphasis.runningFill))
                    .overlay {
                        Canvas { context, size in
                            var path = Path()
                            var x = -size.height
                            while x < size.width {
                                path.move(to: CGPoint(x: x, y: size.height))
                                path.addLine(to: CGPoint(x: x + size.height, y: 0))
                                x += 6
                            }
                            context.stroke(path, with: .color(color.opacity(Emphasis.halo)), lineWidth: 1.5)
                        }
                        .clipShape(shape)
                    }
                    .overlay { shape.strokeBorder(color, lineWidth: BorderWidth.hairline) }
            } else {
                shape.fill(color)
            }
            if showsLabel {
                // The whole name or none: a segment too narrow for it shows only the duration.
                let duration = Text(
                    shortDuration((entry.end ?? journalNow).timeIntervalSince(max(entry.start, day.date)))
                )
                .font(TextRole.duration(.caption2))
                .fixedSize()
                ViewThatFits(in: .horizontal) {
                    VStack(alignment: .leading, spacing: 0) {
                        Text(entry.taskName)
                            .font(TextRole.captionEmphasis)
                            .fixedSize()
                        duration.opacity(Emphasis.restingBar)
                    }
                    duration.fontWeight(.semibold)
                    Color.clear.frame(width: 0)
                }
                .foregroundStyle(entry.isRunning ? AnyShapeStyle(color) : AnyShapeStyle(.white))
                .padding(.horizontal, Spacing.small)
            }
        }
        .shadow(color: isHighlighted ? color.opacity(Emphasis.halo) : .clear, radius: Spacing.xSmall)
    }
}

private struct HourScale: View {
    let axis: JournalAxis
    let nowHour: Double?
    /// The weekday a carried-over worklog began on, labeled under the edge marker.
    let carriedFrom: String?

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let nowX = nowHour.map { width * axis.position($0) }
            ZStack {
                ForEach(axis.labeledHours, id: \.self) { hour in
                    let x = width * axis.position(Double(hour))
                    // The "now" and "from" labels take the place of an hour label they would touch.
                    let nearNow = nowX.map { abs($0 - x) < 32 } ?? false
                    let nearEdge = carriedFrom != nil && hour == axis.startHour
                    if !nearNow && !nearEdge {
                        label(String(hour), x: x, width: width, style: .tertiary)
                    }
                }
                if let nowX {
                    label("now", x: nowX, width: width, style: .primary)
                        .fontWeight(.semibold)
                }
                if let carriedFrom {
                    Text("← \(carriedFrom)")
                        .font(TextRole.duration(.caption2))
                        .foregroundStyle(.secondary)
                        .fixedSize()
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                }
            }
        }
        .frame(height: 14)
    }

    private func label(_ text: String, x: CGFloat, width: CGFloat, style: HierarchicalShapeStyle) -> some View {
        Text(text)
            .font(TextRole.duration(.caption2))
            .foregroundStyle(style)
            .fixedSize()
            .position(x: min(max(x, Spacing.small), width - Spacing.small - Spacing.xxSmall), y: 7)
    }
}

// MARK: - Totals

/// The ledger's right-hand columns: time per task, longest first, under a header on the ledger's header line, so the
/// two read as one table. A thin bar under each name shows its share; the gaps and the day's total close it on the
/// ledger's own total line.
private struct TaskTotals: View {
    let day: OverviewDay
    let ledger: DayLedger

    var body: some View {
        let totals = day.totalsByTask(now: journalNow)
        let longest = totals.first?.duration ?? 1
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("By task")
                Spacer()
                Text("Total")
            }
            .ledgerHeaderStyle()
            Divider()
            if totals.isEmpty {
                Text("Nothing tracked")
                    .font(TextRole.detail)
                    .foregroundStyle(.tertiary)
                    .frame(height: JournalLayout.rowHeight)
            }
            ForEach(totals, id: \.taskID) { total in
                let color = taskColor(total.taskID)
                VStack(alignment: .leading, spacing: Spacing.xxSmall) {
                    HStack(spacing: Spacing.small) {
                        Text(total.taskName)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        Spacer(minLength: Spacing.xSmall)
                        Text(shortDuration(total.duration))
                            .font(TextRole.duration(.body))
                    }
                    GeometryReader { proxy in
                        Capsule()
                            .fill(color)
                            .frame(width: max(BorderWidth.needle, proxy.size.width * total.duration / longest))
                    }
                    .frame(height: JournalLayout.shareBarHeight)
                }
                .padding(.vertical, Spacing.small)
                .help(total.taskName)
            }
            if ledger.gapCount > 0 {
                HStack(spacing: Spacing.small) {
                    Text("Gaps").italic()
                    Spacer(minLength: Spacing.xSmall)
                    Text(shortDuration(ledger.gapTotal)).monospacedDigit()
                }
                .font(TextRole.detail)
                .foregroundStyle(.tertiary)
                .frame(height: JournalLayout.gapRowHeight)
            }
        }
    }
}

extension View {
    /// The column headers of the ledger and its totals, on one line.
    fileprivate func ledgerHeaderStyle() -> some View {
        font(TextRole.captionEmphasis)
            .foregroundStyle(.secondary)
            .textCase(.uppercase)
            .padding(.bottom, Spacing.xSmall)
    }
}

private struct GapMarker: View {
    var body: some View {
        Circle()
            .strokeBorder(.tertiary, style: StrokeStyle(lineWidth: BorderWidth.hairline, dash: [2, 2]))
            .frame(width: IconSize.marker, height: IconSize.marker)
    }
}

/// The totals on one line for a narrow window: names while they fit, otherwise the color and the time, with the name
/// in the tooltip.
private struct TaskTotalChips: View {
    let day: OverviewDay
    let ledger: DayLedger

    var body: some View {
        ViewThatFits(in: .horizontal) {
            chips(named: true)
            chips(named: false)
        }
    }

    private func chips(named: Bool) -> some View {
        HStack(spacing: Spacing.small) {
            ForEach(day.totalsByTask(now: journalNow), id: \.taskID) { total in
                chip(marker: Circle().fill(taskColor(total.taskID)), name: named ? total.taskName : nil,
                     duration: total.duration)
                    .help(total.taskName)
            }
            if ledger.gapCount > 0 {
                chip(marker: GapMarker(), name: named ? "Gaps" : nil, duration: ledger.gapTotal)
                    .foregroundStyle(.secondary)
                    .help("Gaps")
            }
        }
        .fixedSize()
    }

    private func chip(marker: some View, name: String?, duration: TimeInterval) -> some View {
        HStack(spacing: Spacing.xSmall) {
            marker.frame(width: IconSize.marker, height: IconSize.marker)
            if let name { Text(name).lineLimit(1) }
            Text(shortDuration(duration)).monospacedDigit().fontWeight(.medium)
        }
        .font(TextRole.detail)
        .padding(.horizontal, Spacing.small)
        .padding(.vertical, Spacing.xSmall)
        .background(.quinary, in: Capsule())
    }
}

// MARK: - Ledger

private struct LedgerList: View {
    let day: OverviewDay
    let ledger: DayLedger
    let focus: JournalFocus?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: Spacing.small) {
                Text("Time").frame(width: JournalLayout.rangeColumn, alignment: .leading)
                Text("Task").frame(maxWidth: .infinity, alignment: .leading)
                Text("Duration").frame(width: JournalLayout.durationColumn, alignment: .trailing)
            }
            .ledgerHeaderStyle()
            Divider()
            if ledger.lines.isEmpty {
                Label("No worklogs on this day", systemImage: "clock")
                    .foregroundStyle(.secondary)
                    .padding(.vertical, Spacing.large)
            }
            ForEach(ledger.lines) { line in
                switch line {
                case .worklog(let entry):
                    let focused = focus?.entryID == entry.id
                    LedgerRow(entry: entry, day: day, isFocused: focused)
                        .overlay(alignment: .topTrailing) {
                            if focused && focus?.showsMenu == true {
                                WorklogMenuMock()
                                    .offset(x: -Spacing.xxLarge, y: JournalLayout.rowHeight - Spacing.xSmall)
                            }
                        }
                        .zIndex(focused ? 1 : 0)
                case .gap(let start, let end):
                    GapRow(start: start, end: end)
                }
            }
            if !ledger.lines.isEmpty {
                Divider().padding(.top, Spacing.xSmall)
                HStack(spacing: Spacing.small) {
                    Text("Day total")
                        .font(TextRole.detailEmphasis)
                        .foregroundStyle(.secondary)
                    Spacer(minLength: Spacing.xSmall)
                    DurationLabel(duration: DurationText(duration: day.total(now: journalNow)))
                        .font(TextRole.duration(.body))
                        .fontWeight(.semibold)
                }
                .frame(height: JournalLayout.rowHeight)
            }
        }
    }
}

/// One worklog: its times, a stripe and its task, and how long it ran inside this day. A hovered or selected row
/// shows the worklog's actions before the duration and lifts its segment in the day strip; the same actions sit in
/// its context menu, Return edits the times and Delete removes it.
private struct LedgerRow: View {
    let entry: OverviewEntry
    let day: OverviewDay
    let isFocused: Bool

    private var startsEarlier: Bool { entry.start < day.date }
    private var endsLater: Bool { (entry.end ?? journalNow) > dayEnd(day) }

    var body: some View {
        let accent = entry.isRunning ? entry.color : Color.primary
        HStack(spacing: Spacing.small) {
            Text(range)
                .font(TextRole.duration(.body))
                .fontWeight(entry.isRunning ? .semibold : .regular)
                .foregroundStyle(accent)
                .lineLimit(1)
                .frame(width: JournalLayout.rangeColumn, alignment: .leading)
            HStack(spacing: Spacing.small) {
                RoundedRectangle(cornerRadius: JournalLayout.taskStripe / 2)
                    .fill(entry.color)
                    .frame(width: JournalLayout.taskStripe, height: IconSize.regular)
                Text(entry.taskName)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .layoutPriority(-1)
                if startsEarlier {
                    tag("from \(entry.start.formatted(.dateTime.weekday(.abbreviated)))")
                } else if endsLater {
                    tag("into \(dayEnd(day).formatted(.dateTime.weekday(.abbreviated)))")
                }
                Spacer(minLength: Spacing.xSmall)
                if isFocused { WorklogActionButtons(isRunning: entry.isRunning) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            DurationLabel(duration: DurationText(duration: partInDay))
                .font(TextRole.duration(.body))
                .fontWeight(entry.isRunning ? .semibold : .regular)
                .foregroundStyle(accent)
                .lineLimit(1)
                .frame(width: JournalLayout.durationColumn, alignment: .trailing)
        }
        .frame(height: JournalLayout.rowHeight)
        .background {
            RoundedRectangle(cornerRadius: CornerRadius.small, style: .continuous)
                .fill(isFocused ? AnyShapeStyle(Color.accentColor.opacity(Emphasis.hoverTint)) : AnyShapeStyle(.clear))
                .padding(.horizontal, -Spacing.small)
        }
    }

    private var range: String {
        let end = entry.end.map(clock) ?? "now"
        return "\(clock(entry.start)) – \(end)"
    }

    private var partInDay: TimeInterval {
        let start = max(entry.start, day.date)
        let end = min(entry.end ?? journalNow, dayEnd(day))
        return max(0, end.timeIntervalSince(start))
    }

    private func tag(_ text: String) -> some View {
        Text(text)
            .font(TextRole.caption)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, Spacing.xSmall)
            .padding(.vertical, Spacing.xxSmall)
            .background(.quinary, in: Capsule())
    }
}

/// A quiet line between two worklogs: when nothing was tracked and for how long. A gap of more than three hours, such
/// as the night, reads as time off.
private struct GapRow: View {
    let start: Date
    let end: Date

    var body: some View {
        let length = end.timeIntervalSince(start)
        let isOff = length >= JournalLayout.offThreshold
        HStack(spacing: Spacing.small) {
            Text("\(clock(start)) – \(clock(end))")
                .font(TextRole.duration(.subheadline))
                .foregroundStyle(.tertiary)
                .lineLimit(1)
                .frame(width: JournalLayout.rangeColumn, alignment: .leading)
            HStack(spacing: Spacing.small) {
                DashedLine()
                    .stroke(.quaternary, style: StrokeStyle(lineWidth: BorderWidth.hairline, dash: [3, 3]))
                    .frame(width: JournalLayout.taskStripe, height: IconSize.regular)
                Text(isOff ? "Off" : "Gap")
                    .font(TextRole.detail)
                    .italic()
                    .foregroundStyle(.tertiary)
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(shortDuration(length))
                .font(TextRole.duration(.subheadline))
                .foregroundStyle(.tertiary)
                .lineLimit(1)
                .frame(width: JournalLayout.durationColumn, alignment: .trailing)
        }
        .frame(height: JournalLayout.gapRowHeight)
    }
}

nonisolated private struct DashedLine: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.midX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.midX, y: rect.maxY))
        return path
    }
}

// MARK: - Actions (drawn, not wired)

private struct WorklogActionButtons: View {
    let isRunning: Bool

    var body: some View {
        HStack(spacing: Spacing.xxSmall) {
            button("clock.arrow.circlepath", help: "Edit times… (↩)")
            button("scissors", help: "Split…")
            button("arrow.right.square", help: "Move to task…")
            button("trash", help: "Delete… (⌫)")
                .opacity(isRunning ? Emphasis.disabled : Emphasis.full)
        }
    }

    private func button(_ symbol: String, help: String) -> some View {
        Image(systemName: symbol)
            .font(TextRole.detailEmphasis)
            .foregroundStyle(.secondary)
            .frame(width: IconSize.button, height: IconSize.button)
            .background(.background.opacity(Emphasis.halo), in: Circle())
            .help(help)
    }
}

/// A static drawing of the row's context menu, as it opens on a right click.
private struct WorklogMenuMock: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            item("Edit times…", shortcut: "↩", highlighted: true)
            item("Split…", shortcut: "")
            item("Move to task…", shortcut: "⌘M")
            Divider().padding(.vertical, Spacing.xSmall)
            item("Open task", shortcut: "")
            Divider().padding(.vertical, Spacing.xSmall)
            item("Delete…", shortcut: "⌫", destructive: true)
        }
        .padding(Spacing.xSmall)
        .frame(width: JournalLayout.menuWidth)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: CornerRadius.medium, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: CornerRadius.medium, style: .continuous)
                .strokeBorder(.quaternary, lineWidth: BorderWidth.hairline)
        }
        .shadow(color: .black.opacity(Emphasis.pressedTint), radius: Spacing.medium, y: Spacing.xSmall)
    }

    private func item(_ title: String, shortcut: String, highlighted: Bool = false, destructive: Bool = false)
        -> some View
    {
        HStack {
            Text(title)
            Spacer()
            Text(shortcut).foregroundStyle(highlighted ? Color.white.opacity(Emphasis.restingBar) : .secondary)
        }
        .font(TextRole.body)
        .foregroundStyle(highlighted ? Color.white : destructive ? ColorRole.error : .primary)
        .padding(.horizontal, Spacing.small)
        .padding(.vertical, Spacing.xSmall)
        .background(
            highlighted ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.clear),
            in: RoundedRectangle(cornerRadius: CornerRadius.small, style: .continuous))
    }
}
