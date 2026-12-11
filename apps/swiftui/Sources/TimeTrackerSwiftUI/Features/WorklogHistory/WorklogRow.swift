import SwiftUI
import TrackerClient

/// One worklog's part of a day on one line: the worklog's times, the part's bar on the hour axis and its duration. A
/// double click opens the times for editing, and the context menu holds the worklog's actions. VoiceOver users reach
/// the same actions through the row's accessibility actions.
struct WorklogRow: View {
    let row: WorklogDayRow
    let axis: WorklogHourAxis
    let color: Color
    @Environment(WorklogCorrectionStore.self) private var correction
    @State private var isHovered = false

    var body: some View {
        HStack {
            HStack(spacing: HistoryColumns.spacing) {
                Text(row.range)
                    .monospacedDigit()
                    .lineLimit(1)
                    .fontWeight(row.isRunning ? .semibold : .regular)
                    .foregroundStyle(row.isRunning ? color : Color.primary)
                    .frame(width: HistoryColumns.range, alignment: .leading)
                WorklogBar(
                    startHour: row.startHour, endHour: row.endHour, isRunning: row.isRunning, axis: axis, color: color,
                    highlighted: isHovered || row.isRunning)
                Group {
                    if let duration = row.duration {
                        DurationLabel(duration: duration)
                    } else {
                        Text("–")
                    }
                }
                .font(TextRole.duration(.body))
                .fontWeight(row.isRunning ? .semibold : .regular)
                .foregroundStyle(row.isRunning ? color : Color.primary)
                .lineLimit(1)
                .frame(width: HistoryColumns.duration, alignment: .trailing)
            }
            // VoiceOver reads the times, the duration and whether it runs as one line.
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(row.accessibilityLabel)
            .accessibilityIdentifier("worklog-history.summary.\(row.id)")
            .accessibilityActions {
                WorklogActions(worklog: row.worklog, identifierPrefix: "worklog-history.row-action") { Text($0.title) }
            }
        }
        .frame(minHeight: HistoryColumns.rowHeight)
        .background {
            RoundedRectangle(cornerRadius: CornerRadius.small, style: .continuous)
                .fill(isHovered ? AnyShapeStyle(.quinary) : AnyShapeStyle(.clear))
                .padding(.horizontal, -Spacing.small)
        }
        // No content shape: it would also become the row's accessibility shape, which breaks hit testing once the
        // history scrolls. The range, the bar's track and the duration cover the row for the double click.
        .onHover { isHovered = $0 }
        .onTapGesture(count: 2) { correction.open(worklog: row.worklog) }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("worklog-history.row.\(row.id)")
        .contextMenu {
            WorklogActions(worklog: row.worklog, identifierPrefix: "worklog-history.row-menu") { Text($0.title) }
        }
    }
}
