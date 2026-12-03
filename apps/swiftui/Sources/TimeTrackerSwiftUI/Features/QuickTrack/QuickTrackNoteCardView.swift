import SwiftUI
import TrackerClient

/// The note card that ⌘E shows in place of the Quick Track list: the task with its rounded time, the editor, and the
/// row ⌘D copies. ⌘↩ saves and returns to the list, ⌘D also copies the row, and Esc drops the draft and goes back.
/// The panel handles ⌘↩ and ⌘D, because they're key equivalents.
struct QuickTrackNoteCardView: View {
    let card: QuickTrackNoteCard
    let store: QuickTrackStore
    @FocusState private var editorFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            VStack(alignment: .leading, spacing: Spacing.small) {
                if let day = card.savesToDay {
                    Text("Note for \(day.formatted(.dateTime.weekday(.wide).day().month(.wide)))")
                        .font(TextRole.caption)
                        .foregroundStyle(ColorRole.attention)
                }
                TextEditor(text: Binding(get: { card.text }, set: { store.setNoteText($0) }))
                    .font(TextRole.note)
                    .scrollContentBackground(.hidden)
                    .frame(height: QuickTrackLayout.noteEditorHeight)
                    .padding(Spacing.small)
                    .background(.background.opacity(Emphasis.restingBar), in: .rect(cornerRadius: CornerRadius.medium))
                    .overlay {
                        RoundedRectangle(cornerRadius: CornerRadius.medium)
                            .strokeBorder(Color.accentColor, lineWidth: BorderWidth.focus)
                    }
                    .focused($editorFocused)
                    .onKeyPress(.escape) {
                        store.closeNote()
                        return .handled
                    }
                    .accessibilityLabel("Note for \(card.name)")
                    .accessibilityIdentifier("quick-track.note-editor")
                if let counter = card.counterText {
                    Text(counter)
                        .font(TextRole.caption)
                        .monospacedDigit()
                        .foregroundStyle(ColorRole.attention)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
                if card.conflict {
                    NoteConflictMessage { store.reloadNote() }
                } else if let error = card.error {
                    Text(error)
                        .font(TextRole.caption)
                        .foregroundStyle(ColorRole.error)
                        .accessibilityIdentifier("quick-track.note-error")
                }
                // A note for an earlier day isn't part of today's copy.
                if let copiesAs = card.copiesAs {
                    Text("Copies as \(copiesAs)")
                        .font(TextRole.copyPreview)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .accessibilityIdentifier("quick-track.note-copies-as")
                }
            }
            .padding(Spacing.large)
            Divider()
            HStack(spacing: Spacing.large) {
                KeyHint(key: "⌘↩", action: "Save")
                KeyHint(key: "⌘D", action: "Save and copy row")
                KeyHint(key: "esc", action: "Back")
                Spacer()
            }
            .font(TextRole.caption)
            .foregroundStyle(.secondary)
            .padding(.horizontal, Spacing.large)
            .padding(.vertical, Spacing.small)
            .accessibilityHidden(true)
        }
        .onAppear { DispatchQueue.main.async { editorFocused = true } }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("quick-track.note-card")
    }

    private var header: some View {
        HStack(spacing: Spacing.small) {
            Button {
                store.closeNote()
            } label: {
                Image(systemName: "chevron.left")
            }
            .buttonStyle(.icon(.compact))
            .disabled(card.isSaving)
            .help("Back to the list")
            .accessibilityLabel("Back")
            TaskIndicatorView(taskID: card.taskID, isRunning: false, hasTimeToday: true)
            Text(card.name)
                .font(TextRole.prominentInput)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: Spacing.medium)
            VStack(alignment: .trailing, spacing: Spacing.xxSmall) {
                Text("Today")
                    .font(TextRole.caption)
                    .foregroundStyle(.secondary)
                Text(card.durationText)
                    .font(TextRole.duration())
            }
            .accessibilityElement(children: .combine)
        }
        .padding(.horizontal, Spacing.large)
        .padding(.vertical, Spacing.medium)
    }
}
