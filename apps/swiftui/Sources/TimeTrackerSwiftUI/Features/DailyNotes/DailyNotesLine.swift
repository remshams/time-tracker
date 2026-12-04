import SwiftUI
import TrackerClient

/// The "Notes" line under today's summary. It opens "Today's notes" in the detail area and shows how many of today's
/// tasks have a note: a ring that stays orange while notes are missing and turns green once all are written. The ring
/// hides while nothing was tracked today or the notes haven't loaded. Only this line is highlighted while the page
/// shows.
struct DailyNotesLine: View {
    @Environment(DailyNotesStore.self) private var notes
    @State private var isHovered = false

    var body: some View {
        let summary = notes.summary
        Button {
            notes.openPage()
        } label: {
            HStack(spacing: Spacing.small) {
                Image(systemName: "note.text")
                    .foregroundStyle(Color.accentColor)
                    .frame(width: IconSize.regular, height: IconSize.regular)
                    .accessibilityHidden(true)
                Text("Notes")
                    .font(TextRole.status)
                Spacer(minLength: Spacing.small)
                if summary.showsProgress {
                    NotesProgressRing(
                        written: summary.written, total: summary.total, isComplete: summary.isComplete)
                    Text("\(summary.written)/\(summary.total)")
                        .font(TextRole.caption)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("daily-notes.line.count")
                }
            }
            .padding(.horizontal, Spacing.small)
            .padding(.vertical, Spacing.xSmall)
            .background(background(isOpen: notes.isPageOpen))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .animation(Motion.standard, value: isHovered)
        .help("Today's notes")
        .accessibilityLabel("Notes")
        .accessibilityValue(accessibilityValue(summary))
        .accessibilityAddTraits(notes.isPageOpen ? .isSelected : [])
        .accessibilityIdentifier("daily-notes.line")
    }

    private func background(isOpen: Bool) -> some View {
        RoundedRectangle(cornerRadius: CornerRadius.medium, style: .continuous)
            .fill(
                isOpen
                    ? Color.accentColor.opacity(Emphasis.pressedTint)
                    : isHovered ? Color.primary.opacity(Emphasis.restingTint) : Color.clear)
    }

    private func accessibilityValue(_ summary: DailyNotesSummary) -> String {
        guard summary.showsProgress else { return "" }
        return "\(summary.written) of \(summary.total) written"
    }
}

/// A small ring that fills with the share of written notes. It shows only while something was tracked, so `total` is
/// never zero.
private struct NotesProgressRing: View {
    let written: Int
    let total: Int
    let isComplete: Bool

    var body: some View {
        let color = isComplete ? ColorRole.complete : ColorRole.attention
        ZStack {
            Circle().stroke(color.opacity(Emphasis.halo), lineWidth: BorderWidth.progress)
            Circle()
                .trim(from: 0, to: CGFloat(written) / CGFloat(total))
                .stroke(color, style: StrokeStyle(lineWidth: BorderWidth.progress, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
        .frame(width: IconSize.progressRing, height: IconSize.progressRing)
        .accessibilityHidden(true)
    }
}
