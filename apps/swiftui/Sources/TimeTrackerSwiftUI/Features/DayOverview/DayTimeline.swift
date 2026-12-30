import SwiftUI
import TrackerClient

/// The layout values of the timeline that the design tokens don't cover.
private enum TimelineMetrics {
    static let maximumHourHeight: Double = 64
    static let minimumHourHeight: Double = 40
    static let compactMinimumHourHeight: Double = 30
    static let foldHeight: Double = 32
    /// The hour labels' column. It fits the running worklog's time in the 12-hour format, such as "12:48 PM".
    static let gutter: CGFloat = 56
    static let stripe: CGFloat = 3
    static let minimumBlock: CGFloat = 18
    static let twoLineBlock: CGFloat = 34
    /// A narrow block from this height up puts the project and the times on a line each.
    static let threeLineBlock: CGFloat = 48
    /// A gap's mark shows its length from this height up.
    static let gapLabel: CGFloat = 14
    /// Worklogs shorter than this many hours show only the task and its project; the times are in the tooltip.
    static let shortWorklog = 20.0 / 60
    /// Next to its duration, a task name keeps at least this width. With less room, the block shows only the name.
    static let nameBesideDuration: CGFloat = 48
    /// Next to its project, a task name keeps at least this width, and the project at least the other one. With less
    /// room, the block shows only the name.
    static let nameBesideProject: CGFloat = 40
    static let projectBesideName: CGFloat = 32
    static let hourLabelLift: CGFloat = 7
    /// An hour label closer than this to the running worklog's time gives way to it.
    static let runningTimeClearance: CGFloat = 14
    /// How far the needle reaches past the block on each side.
    static let needleOverhang: CGFloat = 4
    static let hatchSpacing: CGFloat = 7
    static let gapDash: [CGFloat] = [3, 3]
}

/// The selected day on a vertical hour axis that scrolls when the day is taller than the detail. The hours stretch to
/// fill the detail and shrink for a long day down to a readable height. Today opens scrolled to its latest worklog
/// and a past day to its first one. Selecting a worklog scrolls it into view.
///
/// A click on a block selects its worklog and a click on empty space clears the selection. While the timeline has the
/// keyboard focus, the up and down arrows select the previous or next worklog and Escape clears the selection.
struct DayTimeline: View {
    let day: DayOverviewDay
    let compact: Bool
    @Environment(DayOverviewStore.self) private var store
    @FocusState private var isFocused: Bool

    private struct Opening: Hashable {
        let date: String
        let count: Int
    }

    var body: some View {
        let timeline = DayOverviewTimeline(day: day)
        GeometryReader { proxy in
            let hourHeight = timeline.fittedHourHeight(
                available: proxy.size.height - 2 * Spacing.medium, foldHeight: TimelineMetrics.foldHeight,
                minimum: compact ? TimelineMetrics.compactMinimumHourHeight : TimelineMetrics.minimumHourHeight,
                maximum: TimelineMetrics.maximumHourHeight)
            ScrollViewReader { scroller in
                ScrollView {
                    DayTimelineCanvas(
                        day: day, timeline: timeline, hourHeight: hourHeight,
                        select: { worklogID in
                            store.selectWorklog(worklogID)
                            isFocused = true
                        }
                    )
                    .padding(.leading, Spacing.small)
                    .padding(.trailing, compact ? Spacing.large : Spacing.xLarge)
                    .padding(.vertical, Spacing.medium)
                }
                .defaultScrollAnchor(
                    openingAnchor(timeline, hourHeight: hourHeight, visibleHeight: proxy.size.height),
                    for: .initialOffset
                )
                .defaultScrollAnchor(.top, for: .alignment)
                // A new scroll view per day and opening, so that each opens at its own anchor.
                .id(Opening(date: day.date, count: store.answeredOpenings))
                .onChange(of: store.selectedSegment?.key) { _, key in
                    guard let key else { return }
                    // The key is the block's identity in the canvas's `ForEach`. A second identity from an `id` modifier on
                    // the block doesn't work here, `scrollTo` then does nothing.
                    withAnimation(Motion.standard) { scroller.scrollTo(key) }
                }
            }
        }
        .focusable()
        .focusEffectDisabled()
        .focused($isFocused)
        .onKeyPress(.upArrow) {
            store.selectAdjacentWorklog(by: -1)
            return .handled
        }
        .onKeyPress(.downArrow) {
            store.selectAdjacentWorklog(by: 1)
            return .handled
        }
        .onKeyPress(.escape) {
            guard store.selectedWorklogID != nil else { return .ignored }
            store.selectWorklog(nil)
            return .handled
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("day-overview.timeline")
    }

    /// Today opens with the latest worklog's end as far down the visible part as it lies down the timeline, so it is
    /// always in view. A past day opens at its earliest worklog.
    private func openingAnchor(
        _ timeline: DayOverviewTimeline, hourHeight: Double, visibleHeight: Double
    ) -> UnitPoint {
        let y =
            store.isTodaySelected
            ? timeline.latestEndFraction(hourHeight: hourHeight, foldHeight: TimelineMetrics.foldHeight)
            : timeline.earliestStartAnchor(
                hourHeight: hourHeight, foldHeight: TimelineMetrics.foldHeight, padding: Spacing.medium,
                visibleHeight: visibleHeight)
        return UnitPoint(x: 0.5, y: y)
    }
}

private struct DayTimelineCanvas: View {
    let day: DayOverviewDay
    let timeline: DayOverviewTimeline
    let hourHeight: Double
    let select: (String?) -> Void
    @Environment(DayOverviewStore.self) private var store

    private func y(_ hour: Double) -> CGFloat {
        timeline.offset(ofHour: hour, hourHeight: hourHeight, foldHeight: TimelineMetrics.foldHeight)
    }

    var body: some View {
        let format = DayOverviewFormat(store: store)
        // Only the last part of the running worklog runs, and it lies on today.
        let running = day.segments.first(where: \.running)
        let placement = timeline.placement(
            hourHeight: hourHeight, foldHeight: TimelineMetrics.foldHeight, minimumBlock: TimelineMetrics.minimumBlock,
            labeledGap: TimelineMetrics.gapLabel + Spacing.xSmall)
        ZStack(alignment: .topLeading) {
            hourGrid(format, runningTimeY: running.map { y($0.endHour) })
            bands(format, labelLanes: placement.foldLabels)
            ForEach(placement.gaps) { mark in
                LaneColumns(lane: mark.lane, height: max(0, mark.height - Spacing.xSmall)) {
                    GapMark(gap: mark.gap, format: format)
                }
                .padding(.leading, TimelineMetrics.gutter)
                .offset(y: mark.top + Spacing.xxSmall)
            }
            ForEach(day.segments) { segment in
                let top = y(segment.startHour)
                let height = max(TimelineMetrics.minimumBlock, y(segment.endHour) - top)
                let lane = placement.lanes[segment.key] ?? .fullWidth
                LaneColumns(lane: lane, height: height) {
                    WorklogBlock(
                        segment: segment, day: day, height: height, sharesWidth: lane.count > 1, format: format,
                        isSelected: segment.worklogId == store.selectedWorklogID, select: select)
                }
                .padding(.leading, TimelineMetrics.gutter)
                // `scrollTo` reads the block's layout frame. An offset or padding would leave that frame's top at 0.
                .alignmentGuide(.top) { _ in -top }
                // A selected block's outline stays above the blocks in the next lanes.
                .zIndex(segment.worklogId == store.selectedWorklogID ? 1 : 0)
            }
            if let running {
                RunningTime(segment: running, format: format)
                    .offset(y: y(running.endHour) - Spacing.small)
            }
        }
        .frame(
            maxWidth: .infinity,
            minHeight: timeline.height(hourHeight: hourHeight, foldHeight: TimelineMetrics.foldHeight),
            alignment: .topLeading
        )
        // A click outside the blocks clears the selection; a block's own click selects it instead. The background makes the
        // empty space clickable. A `contentShape` on the canvas would do that too, but on a day with one worklog
        // accessibility then gives the block the canvas's frame.
        .background { Color.clear.contentShape(Rectangle()) }
        .onTapGesture { select(nil) }
    }

    private func hourGrid(_ format: DayOverviewFormat, runningTimeY: CGFloat?) -> some View {
        ForEach(timeline.labeledHours, id: \.self) { hour in
            let lineY = y(Double(hour))
            ZStack(alignment: .topLeading) {
                Rectangle()
                    .fill(.quaternary)
                    .frame(height: BorderWidth.hairline)
                    .padding(.leading, TimelineMetrics.gutter - Spacing.xSmall)
                    .offset(y: lineY)
                if runningTimeY.map({ abs($0 - lineY) >= TimelineMetrics.runningTimeClearance }) ?? true {
                    Text(format.hour(hour))
                        .font(TextRole.duration(.caption))
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .fixedSize()
                        .frame(width: TimelineMetrics.gutter - Spacing.small, alignment: .trailing)
                        .offset(y: lineY - TimelineMetrics.hourLabelLift)
                }
            }
            .accessibilityHidden(true)
        }
    }

    private func bands(
        _ format: DayOverviewFormat, labelLanes: [Int: DayOverviewTimeline.Lane]
    ) -> some View {
        ForEach(Array(timeline.parts.enumerated()), id: \.offset) { index, part in
            if case .fold(let from, let to, let untrackedSeconds) = part {
                FoldBand(
                    from: from, to: to, untrackedSeconds: untrackedSeconds, format: format,
                    labelLane: labelLanes[index] ?? .fullWidth
                )
                .padding(.leading, TimelineMetrics.gutter)
                .offset(y: y(from) + Spacing.xSmall)
            }
        }
    }
}

/// Puts a block, a gap's mark or a band's label into its lane. What overlaps splits the width, and the empty columns let
/// clicks through.
private struct LaneColumns<Content: View>: View {
    let lane: DayOverviewTimeline.Lane
    let height: CGFloat
    @ViewBuilder let content: Content

    var body: some View {
        HStack(alignment: .top, spacing: Spacing.xxSmall) {
            ForEach(0..<lane.count, id: \.self) { column in
                if column == lane.index {
                    content
                } else {
                    Color.clear
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
        }
        .frame(height: height, alignment: .top)
    }
}

/// VoiceOver reads the timeline from the earliest hour, even though the canvas declares the gaps before the blocks.
private func chronologicalPriority(_ hour: Double) -> Double { -hour }

/// Folded hours: the quiet hours outside the axis with their range, or long untracked time with its length. The band
/// spans the whole width, and its label moves next to a block that reaches into it.
private struct FoldBand: View {
    let from: Double
    let to: Double
    let untrackedSeconds: Int?
    let format: DayOverviewFormat
    let labelLane: DayOverviewTimeline.Lane

    var body: some View {
        LaneColumns(lane: labelLane, height: TimelineMetrics.foldHeight - Spacing.small) {
            label.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background {
            ZigzagEdges()
                .stroke(.quaternary, lineWidth: BorderWidth.hairline)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(untrackedSeconds.map(format.spokenGap) ?? "")
        .accessibilityHidden(untrackedSeconds == nil)
        .accessibilitySortPriority(chronologicalPriority(from))
    }

    private var label: some View {
        HStack(spacing: Spacing.small) {
            if let untrackedSeconds {
                Image(systemName: "moon.zzz")
                    .font(TextRole.statusGlyph)
                Text(format.gap(seconds: untrackedSeconds))
            } else {
                Text("\(format.hour(Int(from))) – \(format.hour(Int(to)))")
            }
        }
        .font(TextRole.caption)
        .foregroundStyle(.tertiary)
        .lineLimit(1)
        // Next to several short worklogs in the smallest window, the lane is a little narrower than the times.
        .minimumScaleFactor(0.7)
    }
}

/// The top and bottom edges of a fold, drawn as zigzags like a folded sheet.
private struct ZigzagEdges: Shape {
    private nonisolated static let step: CGFloat = 6
    private nonisolated static let depth: CGFloat = 2

    nonisolated func path(in rect: CGRect) -> Path {
        var path = Path()
        for y in [rect.minY, rect.maxY] {
            path.move(to: CGPoint(x: rect.minX, y: y))
            var x = rect.minX
            var up = true
            while x < rect.maxX {
                x = min(rect.maxX, x + Self.step)
                path.addLine(to: CGPoint(x: x, y: y + (up ? -Self.depth : Self.depth)))
                up.toggle()
            }
        }
        return path
    }
}

/// Untracked time between two worklogs: a dashed outline with its length.
private struct GapMark: View {
    let gap: DayOverviewGap
    let format: DayOverviewFormat

    var body: some View {
        GeometryReader { proxy in
            RoundedRectangle(cornerRadius: CornerRadius.small, style: .continuous)
                .strokeBorder(
                    .quaternary, style: StrokeStyle(lineWidth: BorderWidth.hairline, dash: TimelineMetrics.gapDash)
                )
                .overlay {
                    if proxy.size.height >= TimelineMetrics.gapLabel {
                        Text(format.gap(seconds: gap.seconds))
                            .font(TextRole.caption)
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                    }
                }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(format.spokenGap(seconds: gap.seconds))
        .accessibilitySortPriority(chronologicalPriority(gap.startHour))
        .accessibilityIdentifier("day-overview.gap.\(gap.start)")
    }
}

/// One worklog's part of the day, as tall as its time and tinted in its task's color. The running one is hatched and
/// ends at the needle. A part that continues across midnight has a flat edge with a chevron on that side. The selected
/// one has a stronger tint and an outline. A click selects the worklog, and the context menu holds its actions.
private struct WorklogBlock: View {
    let segment: DayOverviewSegment
    let day: DayOverviewDay
    let height: CGFloat
    /// Whether the block shares the width with overlapping ones.
    let sharesWidth: Bool
    let format: DayOverviewFormat
    let isSelected: Bool
    let select: (String?) -> Void
    @Environment(TrackingStore.self) private var tracking
    @Environment(ProjectStore.self) private var projects

    private var projectName: String? { projects.name(projectID: segment.projectId) }

    private var color: Color { ColorRole.task(TaskColor.forTaskID(segment.taskId)) }

    /// The block ends a little before its slot, so a block that starts where it ends keeps its edge. Nothing follows
    /// the running part or a part that continues past midnight, so those fill their slot.
    private var drawnHeight: CGFloat {
        segment.running || segment.continuesAfter ? height : height - Spacing.xxSmall
    }

    var body: some View {
        // Only the running part reads the clock, so the other blocks don't redraw every second.
        let seconds = DayOverviewDurations(tracking: tracking, ticking: segment.running).seconds(of: segment)
        let shape = UnevenRoundedRectangle(
            topLeadingRadius: segment.continuesBefore ? 0 : CornerRadius.small,
            bottomLeadingRadius: segment.continuesAfter ? 0 : CornerRadius.small,
            bottomTrailingRadius: segment.continuesAfter ? 0 : CornerRadius.small,
            topTrailingRadius: segment.continuesBefore ? 0 : CornerRadius.small, style: .continuous)
        ZStack(alignment: .topLeading) {
            shape.fill(.background)
            shape.fill(color.opacity(isSelected ? Emphasis.selectedTimelineBlock : Emphasis.timelineBlock))
            if segment.running {
                RunningHatching(
                    color: color.opacity(Emphasis.halo), spacing: TimelineMetrics.hatchSpacing,
                    lineWidth: BorderWidth.hairline
                )
                .clipShape(shape)
            }
            // Inset like a calendar event's bar, so the edges of two blocks that meet stay visible.
            Capsule().fill(color)
                .frame(width: TimelineMetrics.stripe)
                .padding(.top, segment.continuesBefore ? 0 : Spacing.xxSmall)
                .padding(.bottom, segment.continuesAfter ? 0 : Spacing.xxSmall)
                .padding(.leading, Spacing.xxSmall)
            // A one-line label sits in the middle, so it fits a block drawn at the minimum height.
            label(seconds: seconds)
                .padding(.leading, TimelineMetrics.stripe + Spacing.xxSmall + Spacing.small)
                .padding(.trailing, Spacing.small)
                .padding(.vertical, showsTwoLines ? Spacing.xSmall : 0)
                .frame(maxHeight: .infinity, alignment: showsTwoLines ? .topLeading : .leading)
        }
        // The label can't make the block taller than its time or wider than its lane, or it would cover the next block.
        .frame(
            minWidth: 0, maxWidth: .infinity, minHeight: drawnHeight, maxHeight: drawnHeight, alignment: .topLeading
        )
        .clipShape(shape)
        .overlay {
            if isSelected {
                shape.strokeBorder(color, lineWidth: BorderWidth.focus)
            } else if segment.running {
                shape.strokeBorder(color, lineWidth: BorderWidth.hairline)
            }
        }
        // The needle marks the end of the running block at the last reload. It stays in the block's lane and at its drawn
        // end, so it crosses no name, also when the block has just started and is drawn taller than its time.
        .overlay(alignment: .bottom) {
            if segment.running {
                Capsule().fill(color)
                    .frame(height: BorderWidth.needle)
                    .padding(.horizontal, -TimelineMetrics.needleOverhang)
                    .offset(y: BorderWidth.needle / 2)
            }
        }
        // The chevrons sit on the flat edge, half outside the block, so they don't cover its text.
        .overlay(alignment: .top) {
            if segment.continuesBefore { continuation("chevron.compact.up").offset(y: -Spacing.xSmall) }
        }
        .overlay(alignment: .bottom) {
            if segment.continuesAfter { continuation("chevron.compact.down").offset(y: Spacing.xSmall) }
        }
        .frame(maxWidth: .infinity)
        .contentShape(shape)
        .onTapGesture { select(segment.worklogId) }
        .contextMenu {
            WorklogActions(worklog: segment.worklog, identifierPrefix: "day-overview.block-menu") {
                Label($0.title, systemImage: $0.systemImage)
            }
        }
        .help(
            [
                tooltipName(segment.taskName, archived: segment.taskArchived), projectName,
                format.range(of: segment, on: day),
            ].compactMap(\.self).joined(separator: ", ")
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(format.spokenSegment(segment, on: day, projectName: projectName, seconds: seconds))
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilitySortPriority(chronologicalPriority(segment.startHour))
        .accessibilityAction { select(segment.worklogId) }
        .accessibilityActions {
            WorklogActions(worklog: segment.worklog, identifierPrefix: "day-overview.block-action") {
                Text($0.title)
            }
        }
        .accessibilityIdentifier("day-overview.block.\(segment.key)")
    }

    private func continuation(_ systemImage: String) -> some View {
        Image(systemName: systemImage)
            .font(TextRole.statusGlyph)
            .foregroundStyle(color)
    }

    private var isShort: Bool { segment.endHour - segment.startHour < TimelineMetrics.shortWorklog }

    private var showsTwoLines: Bool { !isShort && drawnHeight >= TimelineMetrics.twoLineBlock }

    /// A block with two lines has the project on the second one, and a lower block next to the name. Without room for
    /// everything, the archived tag gives way first, then the duration and then the project; the name always stays. The
    /// tooltip and VoiceOver still name the project and say that the task is archived, and the inspector shows the
    /// duration.
    @ViewBuilder private func label(seconds: Int) -> some View {
        if isShort {
            ViewThatFits(in: .horizontal) {
                if let projectName {
                    if segment.taskArchived { besideProject(projectName) { taggedName.layoutPriority(1) } }
                    besideProject(projectName) { name.layoutPriority(1) }
                    besideProject(projectName) { shortName }
                }
                if segment.taskArchived { taggedName }
                name
            }
        } else if showsTwoLines {
            VStack(alignment: .leading, spacing: Spacing.xxSmall) {
                firstLine(seconds: seconds)
                secondLine
            }
        } else {
            firstLine(seconds: seconds)
        }
    }

    @ViewBuilder private var secondLine: some View {
        if let projectName {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: Spacing.small) {
                    project(projectName)
                    range.fixedSize()
                }
                if drawnHeight >= TimelineMetrics.threeLineBlock {
                    VStack(alignment: .leading, spacing: Spacing.xxSmall) {
                        project(projectName)
                        range
                    }
                } else {
                    project(projectName)
                }
            }
        } else {
            range
        }
    }

    private func firstLine(seconds: Int) -> some View {
        ViewThatFits(in: .horizontal) {
            if let projectName, !showsTwoLines {
                if segment.taskArchived {
                    line(seconds: seconds) { besideProject(projectName) { taggedName.layoutPriority(1) } }
                }
                line(seconds: seconds) { besideProject(projectName) { name.layoutPriority(1) } }
                line(seconds: seconds) { besideProject(projectName) { shortName } }
                besideProject(projectName) { shortName }
            }
            if segment.taskArchived { line(seconds: seconds) { taggedName } }
            line(seconds: seconds) { name }
            line(seconds: seconds) { name.frame(idealWidth: TimelineMetrics.nameBesideDuration) }
            name
        }
    }

    private func line(seconds: Int, @ViewBuilder name: () -> some View) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Spacing.small) {
            name()
            // A lane leaves no room for the times on one line; the tooltip and VoiceOver still name them.
            if !showsTwoLines && !sharesWidth { range.layoutPriority(projectName == nil ? 0 : 1) }
            Spacer(minLength: Spacing.xSmall)
            duration(seconds)
        }
    }

    private func besideProject(_ projectName: String, @ViewBuilder name: () -> some View) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Spacing.small) {
            name()
            project(projectName)
        }
    }

    private func project(_ name: String) -> some View {
        ShortenedToFit(readableWidth: TimelineMetrics.projectBesideName) {
            Text(name)
                .font(TextRole.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
        }
    }

    private var shortName: some View {
        ShortenedToFit(readableWidth: TimelineMetrics.nameBesideProject) { name }
    }

    private var name: some View {
        Text(segment.taskName)
            .font(TextRole.captionEmphasis)
            .lineLimit(1)
            .truncationMode(.tail)
    }

    private var taggedName: some View {
        HStack(alignment: .firstTextBaseline, spacing: Spacing.xSmall) {
            name
            ArchivedTag()
        }
    }

    private func duration(_ seconds: Int) -> some View {
        DurationLabel(duration: DurationText(seconds: seconds))
            .font(TextRole.duration(.caption).weight(.semibold))
            .foregroundStyle(segment.running ? color : Color.primary)
            .lineLimit(1)
            .fixedSize()
    }

    private var range: some View {
        Text(format.range(of: segment, on: day))
            .font(TextRole.duration(.caption))
            .fontWeight(segment.running ? .semibold : .regular)
            .foregroundStyle(segment.running ? color : Color.secondary)
            .lineLimit(1)
    }
}

/// The time of the last reload, at its place in the hour column.
private struct RunningTime: View {
    let segment: DayOverviewSegment
    let format: DayOverviewFormat

    var body: some View {
        Text(format.time(of: segment.end))
            .font(TextRole.duration(.caption).weight(.semibold))
            .foregroundStyle(ColorRole.task(TaskColor.forTaskID(segment.taskId)))
            .lineLimit(1)
            .fixedSize()
            .frame(width: TimelineMetrics.gutter - Spacing.small, height: Spacing.large, alignment: .trailing)
            .accessibilityHidden(true)
    }
}
