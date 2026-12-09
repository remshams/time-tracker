import SwiftUI
import TrackerClient

/// The last 7 days, oldest first. Each chip shows its weekday, date and total, and a bar split by task. A narrow
/// detail leaves the total to the chip's tooltip and VoiceOver. Clicking a chip selects its day.
struct DayStrip: View {
    let compact: Bool
    @Environment(DayOverviewStore.self) private var store

    var body: some View {
        let longest = store.days.map(\.totalSeconds).max() ?? 0
        HStack(spacing: compact ? Spacing.xSmall : Spacing.small) {
            ForEach(store.days) { day in
                DayChip(
                    day: day, isSelected: day.date == store.selectedDay?.date,
                    isToday: day.date == store.days.last?.date,
                    longestSeconds: longest, compact: compact)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("day-overview.strip")
    }
}

private enum ChipMetrics {
    static let height: CGFloat = 36
    static let compactHeight: CGFloat = 30
    static let shareBar: CGFloat = 4
}

private struct DayChip: View {
    let day: DayOverviewDay
    let isSelected: Bool
    let isToday: Bool
    let longestSeconds: Int
    let compact: Bool
    @Environment(DayOverviewStore.self) private var store
    @Environment(TrackingStore.self) private var tracking

    var body: some View {
        let format = DayOverviewFormat(store: store)
        // Only a day with a running worklog ticks, so the other chips don't observe the clock.
        let seconds =
            day.segments.contains(where: \.running)
            ? DayOverviewDurations(tracking: tracking).totalSeconds(of: day) : day.totalSeconds
        let shape = RoundedRectangle(cornerRadius: CornerRadius.medium, style: .continuous)
        let weekday = format.weekday(of: day)
        Button {
            store.selectDay(day.date)
        } label: {
            VStack(alignment: .leading, spacing: Spacing.xSmall) {
                HStack(alignment: .firstTextBaseline, spacing: Spacing.xSmall) {
                    Text(compact ? String(weekday.prefix(2)) : weekday)
                        .font(TextRole.captionEmphasis)
                        .foregroundStyle(isToday ? Color.accentColor : isSelected ? Color.primary : Color.secondary)
                    Text(format.dayOfMonth(of: day))
                        .font(TextRole.caption)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                    if !compact {
                        Spacer(minLength: 0)
                        Text(DurationText(seconds: seconds).hoursAndMinutes)
                            .font(TextRole.duration(.callout).weight(.semibold))
                            .foregroundStyle(seconds > 0 ? Color.primary : Color.secondary)
                    }
                }
                .lineLimit(1)
                DayShareBar(day: day, longestSeconds: longestSeconds)
            }
            .padding(.vertical, Spacing.xSmall + Spacing.xxSmall)
            .padding(.horizontal, compact ? Spacing.xSmall + Spacing.xxSmall : Spacing.small)
            .frame(maxWidth: .infinity, minHeight: compact ? ChipMetrics.compactHeight : ChipMetrics.height)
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
        .frame(height: ChipMetrics.shareBar)
        .accessibilityHidden(true)
    }
}
