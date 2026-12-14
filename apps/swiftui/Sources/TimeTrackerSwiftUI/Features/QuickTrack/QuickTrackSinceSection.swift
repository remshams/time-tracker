import SwiftUI
import TrackerClient

/// The Quick Track step that picks when the chosen task started: suggested times and a preview of the switch.
struct QuickTrackSinceSection: View {
    let since: QuickTrackSinceContent
    let choose: (Int) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.medium) {
            HStack(spacing: Spacing.small) {
                TaskIndicatorView(taskID: since.task.id, isRunning: false, hasTimeToday: true)
                Text("Switch to \(since.task.name) since")
                    .font(TextRole.heading)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            if since.typed.isEmpty {
                suggestions
            }
            if let problem = since.problem {
                Text(problem)
                    .font(TextRole.detail)
                    .foregroundStyle(ColorRole.error)
                    .accessibilityIdentifier("quick-track.since.problem")
            }
            if let started = since.started {
                QuickTrackSincePreview(stopped: since.stopped, started: started)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, Spacing.large)
        .padding(.vertical, Spacing.medium)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("quick-track.since")
    }

    private var suggestions: some View {
        HStack(spacing: Spacing.small) {
            ForEach(Array(since.options.enumerated()), id: \.element.id) { index, option in
                QuickTrackSinceChip(option: option, isSelected: since.selected == index) { choose(index) }
            }
        }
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
        .accessibilityLabel("Since \(option.time), \(option.ago)")
        .accessibilityValue(isSelected ? "Highlighted" : "")
        .accessibilityIdentifier("quick-track.since.\(option.time)")
        .accessibilityAction(.default, choose)
    }
}

/// The switch as two bars drawn to scale: the running task until the chosen time and the chosen task after it.
private struct QuickTrackSincePreview: View {
    let stopped: QuickTrackSinceSegment?
    let started: QuickTrackSinceSegment

    var body: some View {
        let segments = [stopped, started].compactMap { $0 }
        let total = max(1, segments.reduce(0) { $0 + $1.seconds })
        VStack(alignment: .leading, spacing: Spacing.xSmall) {
            GeometryReader { proxy in
                HStack(spacing: Spacing.xxSmall) {
                    ForEach(Array(segments.enumerated()), id: \.offset) { _, segment in
                        RoundedRectangle(cornerRadius: CornerRadius.small)
                            .fill(ColorRole.task(TaskColor.forTaskID(segment.taskID)).opacity(Emphasis.restingBar))
                            .frame(
                                width: max(
                                    Spacing.xSmall,
                                    (proxy.size.width - Spacing.xxSmall) * CGFloat(segment.seconds) / CGFloat(total)))
                    }
                }
            }
            .frame(height: Spacing.small)
            ForEach(Array(segments.enumerated()), id: \.offset) { _, segment in
                HStack(spacing: Spacing.small) {
                    Text(segment.name).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: Spacing.medium)
                    Text(segment.span).foregroundStyle(.secondary)
                    Text(segment.duration.text).font(TextRole.duration(.caption)).foregroundStyle(.secondary)
                }
                .font(TextRole.detail)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("quick-track.since.preview")
    }
}
