import SwiftUI
import TrackerClient

/// The Quick Track step that picks when the chosen task started: the switch it makes, suggested times and a preview.
struct QuickTrackSinceSection: View {
    let since: QuickTrackSinceContent
    let choose: (Int) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.medium) {
            title
            suggestions
            if let problem = since.problem {
                Label(problem, systemImage: "exclamationmark.triangle.fill")
                    .font(TextRole.detail)
                    .foregroundStyle(ColorRole.error)
                    .accessibilityIdentifier("quick-track.since.problem")
            }
            if let stopped = since.stopped, let started = since.started {
                QuickTrackSincePreview(stopped: stopped, started: started)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, Spacing.large)
        .padding(.vertical, Spacing.medium)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("quick-track.since")
    }

    /// "Checkout redesign → Code review at 16:30".
    private var title: some View {
        HStack(spacing: Spacing.small) {
            TaskIndicatorView(taskID: since.runningTaskID, isRunning: true, hasTimeToday: true)
            Text(since.runningName).lineLimit(1).truncationMode(.middle)
            Image(systemName: "arrow.right").foregroundStyle(.secondary).accessibilityLabel("to")
            TaskIndicatorView(taskID: since.task.id, isRunning: false, hasTimeToday: true)
            Text(since.task.name).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: Spacing.small)
            Text(since.chosenText.map { "at \($0)" } ?? "at –")
                .font(TextRole.duration(.headline))
                .foregroundStyle(since.chosenText == nil ? .secondary : .primary)
        }
        .font(TextRole.heading)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("quick-track.since.title")
    }

    private var suggestions: some View {
        HStack(spacing: Spacing.small) {
            ForEach(Array(since.options.enumerated()), id: \.element.id) { index, option in
                QuickTrackSinceChip(option: option, isSelected: since.selected == index) { choose(index) }
            }
        }
        // A typed time replaces the suggestions; they stay as a reference and a click still picks one.
        .opacity(since.typed.isEmpty ? Emphasis.full : Emphasis.disabled)
    }
}

/// A suggested start time.
private struct QuickTrackSinceChip: View {
    let option: QuickTrackSinceOption
    let isSelected: Bool
    let choose: () -> Void
    @State private var isHovered = false

    var body: some View {
        VStack(spacing: Spacing.xxSmall) {
            Text(option.time).font(TextRole.duration())
            Text(option.ago).font(TextRole.caption).foregroundStyle(.secondary)
        }
        .padding(.horizontal, Spacing.medium)
        .padding(.vertical, Spacing.xSmall)
        .background(
            RoundedRectangle(cornerRadius: CornerRadius.medium)
                .fill(
                    isSelected
                        ? Color.accentColor.opacity(Emphasis.pressedTint)
                        : Color.primary.opacity(isHovered ? Emphasis.hoverTint : Emphasis.restingTint))
        )
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
        .onTapGesture(perform: choose)
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel("At \(option.time), \(option.ago)")
        .accessibilityValue(isSelected ? "Highlighted" : "")
        .accessibilityIdentifier("quick-track.since.\(option.time)")
        .accessibilityAction(.default, choose)
    }
}

/// The switch as two bars drawn to scale, with the running task until the chosen time and the chosen task after it.
private struct QuickTrackSincePreview: View {
    let stopped: QuickTrackSinceSegment
    let started: QuickTrackSinceSegment

    var body: some View {
        let total = CGFloat(max(1, stopped.seconds + started.seconds))
        VStack(alignment: .leading, spacing: Spacing.xSmall) {
            GeometryReader { proxy in
                let width = proxy.size.width - Spacing.xxSmall
                HStack(spacing: Spacing.xxSmall) {
                    bar(stopped, width: max(Spacing.xSmall, width * CGFloat(stopped.seconds) / total))
                    bar(started, width: max(Spacing.xSmall, width * CGFloat(started.seconds) / total))
                }
            }
            .frame(height: Spacing.small)
            row(stopped)
            row(started)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("quick-track.since.preview")
    }

    private func bar(_ segment: QuickTrackSinceSegment, width: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: CornerRadius.small)
            .fill(ColorRole.task(TaskColor.forTaskID(segment.taskID)).opacity(Emphasis.restingBar))
            .frame(width: width)
    }

    private func row(_ segment: QuickTrackSinceSegment) -> some View {
        HStack(spacing: Spacing.small) {
            Text(segment.name).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: Spacing.medium)
            Text(segment.span).font(TextRole.duration(.subheadline)).foregroundStyle(.secondary)
            Text(segment.duration)
                .font(TextRole.duration(.subheadline))
                .frame(minWidth: IconSize.dialogBadge + Spacing.medium, alignment: .trailing)
        }
        .font(TextRole.detail)
    }
}
