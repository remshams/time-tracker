import SwiftUI
import TrackerClient

/// One project's time on the day, with a bar for its share of the day's total that its tasks split, and below it the
/// time of each task.
struct ProjectTotalSection: View {
    let total: DayOverviewProjectTotal
    let day: DayOverviewDay
    @Environment(ProjectStore.self) private var projects
    @Environment(TrackingStore.self) private var tracking

    var body: some View {
        let tasks = day.taskTotals(in: total)
        let isRunning = day.isRunning(total)
        let seconds = DayOverviewDurations(tracking: tracking, ticking: isRunning).seconds(of: total, on: day)
        let name = projects.name(projectID: total.projectId) ?? "No project"
        VStack(alignment: .leading, spacing: Spacing.small) {
            HStack(alignment: .firstTextBaseline, spacing: Spacing.small) {
                Text(name)
                    .font(TextRole.detailEmphasis)
                    .lineLimit(2)
                Spacer(minLength: Spacing.xSmall)
                DurationLabel(duration: DurationText(seconds: seconds))
                    .font(TextRole.duration(.callout))
                    .fixedSize()
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(name), \(spokenDuration(seconds))")
            .accessibilityAddTraits(.isHeader)
            .accessibilityIdentifier("day-overview.project-total.\(total.projectId ?? "none")")
            TaskSplitBar(
                totals: tasks, fullSeconds: day.totalSeconds, height: DayOverviewMetrics.projectBar,
                gap: BorderWidth.hairline, minimum: DayOverviewMetrics.projectBar / 2)
            ForEach(tasks) { ProjectTaskLine(total: $0, day: day) }
        }
    }
}

/// The time of one of a project's tasks.
private struct ProjectTaskLine: View {
    let total: DayOverviewTaskTotal
    let day: DayOverviewDay
    @Environment(TrackingStore.self) private var tracking

    var body: some View {
        let isRunning = day.isRunning(total)
        let seconds = DayOverviewDurations(tracking: tracking, ticking: isRunning).seconds(of: total, on: day)
        let color = ColorRole.task(TaskColor.forTaskID(total.taskId))
        HStack(alignment: .firstTextBaseline, spacing: Spacing.small) {
            TaskTotalIndicator(total: total, isRunning: isRunning)
                .scaleEffect(DayOverviewMetrics.projectTaskMark)
            Text(total.taskName).lineLimit(2)
            if total.taskArchived { ArchivedTag() }
            Spacer(minLength: Spacing.xSmall)
            Text(DurationText(seconds: seconds).hoursAndMinutes)
                .monospacedDigit()
                .foregroundStyle(isRunning ? AnyShapeStyle(color) : AnyShapeStyle(.secondary))
                .fixedSize()
        }
        .font(TextRole.detail)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spokenTotal(total, seconds: seconds))
        .accessibilityIdentifier("day-overview.task-total.\(total.taskId)")
    }
}

/// One project in the narrow totals. The line has no room for its tasks, so they are dots, and the tooltip and
/// VoiceOver name them with their time.
struct CompactProjectTotal: View {
    let total: DayOverviewProjectTotal
    let day: DayOverviewDay
    @Environment(DayOverviewStore.self) private var store
    @Environment(ProjectStore.self) private var projects
    @Environment(TrackingStore.self) private var tracking

    var body: some View {
        let format = DayOverviewFormat(store: store)
        let tasks = day.taskTotals(in: total)
        let isRunning = day.isRunning(total)
        let durations = DayOverviewDurations(tracking: tracking, ticking: isRunning)
        let seconds = durations.seconds(of: total, on: day)
        let name = projects.name(projectID: total.projectId) ?? "No project"
        let taskSeconds = tasks.map { ($0, durations.seconds(of: $0, on: day)) }
        let tooltipTimes =
            [(name, seconds)] + taskSeconds.map { (tooltipName($0.taskName, archived: $0.taskArchived), $1) }
        HStack(spacing: Spacing.xSmall) {
            HStack(spacing: -DayOverviewMetrics.compactDotOverlap) {
                ForEach(tasks.prefix(DayOverviewMetrics.compactDots)) { task in
                    Circle()
                        .fill(ColorRole.task(TaskColor.forTaskID(task.taskId)))
                        .frame(width: IconSize.marker, height: IconSize.marker)
                }
            }
            ShortenedToFit(readableWidth: DayOverviewMetrics.compactName) {
                Text(name).lineLimit(1).truncationMode(.tail)
            }
            Text(DurationText(seconds: seconds).hoursAndMinutes)
                .monospacedDigit()
                .fontWeight(.semibold)
                .fixedSize()
        }
        .font(TextRole.caption)
        .help(tooltipTimes.map { "\($0), \(format.shortDuration($1))" }.joined(separator: "\n"))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(name), \(spokenDuration(seconds))")
        .accessibilityValue(taskSeconds.map { spokenTotal($0, seconds: $1) }.joined(separator: "; "))
        .accessibilityIdentifier("day-overview.project-total.\(total.projectId ?? "none")")
    }
}
