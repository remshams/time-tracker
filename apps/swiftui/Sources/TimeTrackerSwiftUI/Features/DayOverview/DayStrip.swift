import SwiftUI
import TrackerClient

/// The last 7 days, oldest first. Each chip shows its weekday, date and total, and a bar split by task. The chips
/// tighten together when a total doesn't fit, and a narrow detail leaves the totals to the chips' tooltips and
/// VoiceOver. Clicking a chip selects its day.
struct DayStrip: View {
    let compact: Bool
    @Environment(DayOverviewStore.self) private var store

    var body: some View {
        Group {
            if compact {
                chips(.withoutTotal)
            } else {
                ViewThatFits(in: .horizontal) {
                    chips(.regular)
                    chips(.tight)
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("day-overview.strip")
    }

    private func chips(_ style: ChipStyle) -> some View {
        let longest = store.days.map(\.totalSeconds).max() ?? 0
        return HStack(spacing: compact ? Spacing.xSmall : Spacing.small) {
            ForEach(store.days) { day in
                DayChip(
                    day: day, isSelected: day.date == store.selectedDay?.date,
                    isToday: day.date == store.days.last?.date,
                    longestSeconds: longest, style: style)
            }
        }
    }
}

private enum ChipStyle {
    case regular
    /// Two letters of the weekday, a smaller total and less padding.
    case tight
    case withoutTotal
}

private enum ChipMetrics {
    static let height: CGFloat = 36
    static let compactHeight: CGFloat = 30
}

private struct DayChip: View {
    let day: DayOverviewDay
    let isSelected: Bool
    let isToday: Bool
    let longestSeconds: Int
    let style: ChipStyle
    @Environment(DayOverviewStore.self) private var store
    @Environment(TrackingStore.self) private var tracking

    var body: some View {
        let format = DayOverviewFormat(store: store)
        // Only a day with a running worklog ticks, so the other chips don't observe the clock.
        let seconds = DayOverviewDurations(tracking: tracking, ticking: day.segments.contains(where: \.running))
            .totalSeconds(of: day)
        let shape = RoundedRectangle(cornerRadius: CornerRadius.medium, style: .continuous)
        let weekday = format.weekday(of: day)
        Button {
            store.selectDay(day.date)
        } label: {
            VStack(alignment: .leading, spacing: Spacing.xSmall) {
                HStack(alignment: .firstTextBaseline, spacing: Spacing.xSmall) {
                    // Every text keeps its width, so a chip with a long total takes more room than the others.
                    Text(style == .regular ? weekday : String(weekday.prefix(2)))
                        .font(TextRole.captionEmphasis)
                        .foregroundStyle(isToday ? Color.accentColor : isSelected ? Color.primary : Color.secondary)
                        .fixedSize()
                    Text(format.dayOfMonth(of: day))
                        .font(TextRole.caption)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .fixedSize()
                    if style != .withoutTotal {
                        Text(DurationText(seconds: seconds).hoursAndMinutes)
                            .font(TextRole.duration(style == .tight ? .caption : .callout).weight(.semibold))
                            .foregroundStyle(seconds > 0 ? Color.primary : Color.secondary)
                            .fixedSize()
                            .frame(maxWidth: .infinity, alignment: .trailing)
                    }
                }
                .lineLimit(1)
                DayShareBar(day: day, longestSeconds: longestSeconds)
            }
            .padding(.vertical, Spacing.xSmall)
            .padding(.horizontal, style == .regular ? Spacing.small : Spacing.xSmall)
            .frame(
                maxWidth: .infinity,
                minHeight: style == .withoutTotal ? ChipMetrics.compactHeight : ChipMetrics.height
            )
            .background(shape.fill(isSelected ? AnyShapeStyle(.quinary) : AnyShapeStyle(.clear)))
            .overlay {
                shape.strokeBorder(
                    isSelected ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.quaternary),
                    lineWidth: isSelected ? BorderWidth.focus : BorderWidth.hairline)
            }
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .help(format.spokenChip(day, seconds: seconds))
        .accessibilityLabel(format.spokenChip(day, seconds: seconds))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier("day-overview.day.\(day.date)")
    }
}

/// A thin bar split by task, as wide as the day's share of the longest day in the strip.
private struct DayShareBar: View {
    let day: DayOverviewDay
    let longestSeconds: Int

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(.quinary)
                HStack(spacing: 0) {
                    ForEach(day.taskTotals) { total in
                        Rectangle()
                            .fill(ColorRole.task(TaskColor.forTaskID(total.taskId)))
                            .frame(
                                width: proxy.size.width * Double(total.seconds) / Double(max(1, longestSeconds)))
                    }
                }
                .clipShape(Capsule())
            }
        }
        .frame(height: DayOverviewMetrics.shareBar)
        .accessibilityHidden(true)
    }
}
