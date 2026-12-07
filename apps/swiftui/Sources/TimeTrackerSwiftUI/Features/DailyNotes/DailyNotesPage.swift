import AppKit
import SwiftUI
import TrackerClient

/// "Today's notes" in the detail area: one row per task with time today, its rounded time and its note, and "Export",
/// which writes the day to a spreadsheet or a PDF.
///
/// A note shows as plain text until the user clicks it; then an editor takes its place. Tab saves the note and moves to
/// the next task, ⌘↩ saves, and Esc discards the draft. The editor with keyboard focus follows the store's
/// `focusedTaskID`. The rows have no lines between them; their spacing and the hover background tell them apart.
struct DailyNotesPage: View {
    @Environment(DailyNotesStore.self) private var notes
    @State private var width: CGFloat = 0

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                DailyNotesHeader()
                if let error = notes.loadError {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .font(TextRole.detail)
                        .foregroundStyle(ColorRole.error)
                        .padding(.bottom, Spacing.medium)
                        .accessibilityIdentifier("daily-notes.error")
                }
                Divider()
                    .padding(.bottom, Spacing.small)
                // Notes from before midnight whose task has no time today stay until they're saved or discarded.
                ForEach(notes.earlierRows) { row in
                    DailyNoteRowView(row: row, draft: notes.drafts[row.taskID], taskColumnWidth: taskColumnWidth)
                }
                if notes.rows.isEmpty {
                    DailyNotesEmptyState()
                } else {
                    ForEach(notes.rows) { row in
                        DailyNoteRowView(row: row, draft: notes.drafts[row.taskID], taskColumnWidth: taskColumnWidth)
                    }
                }
                if !notes.rows.isEmpty || !notes.earlierRows.isEmpty {
                    DailyNotesKeyHints()
                }
            }
            .padding(.horizontal, Spacing.xLarge)
            .padding(.top, Spacing.xLarge)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(.background)
        .onGeometryChange(for: CGFloat.self) {
            $0.size.width
        } action: {
            width = $0
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("daily-notes.page")
    }

    /// The task column takes a share of the page, up to its full width, so every note starts at the same place.
    private var taskColumnWidth: CGFloat {
        min(DailyNotesLayout.taskColumnWidth, width * DailyNotesLayout.taskColumnShare)
    }
}

/// The title, the date with today's total and the missing notes, and "Export".
private struct DailyNotesHeader: View {
    @Environment(DailyNotesStore.self) private var notes

    var body: some View {
        HStack(alignment: .top, spacing: Spacing.large) {
            VStack(alignment: .leading, spacing: Spacing.xxSmall) {
                Text("Today's notes")
                    .font(TextRole.display)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("daily-notes.title")
                Text(notes.summary.subtitle(date: dateText))
                    .font(TextRole.detail)
                    .foregroundStyle(.secondary)
                    // Next to Export in a narrow column the subtitle wraps, so the missing count is never cut off.
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("daily-notes.subtitle")
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if !notes.rows.isEmpty {
                DayExportMenu()
                    // An export before the notes load would present unknown notes as missing.
                    .disabled(!notes.notesLoaded)
            }
        }
        .padding(.bottom, Spacing.large)
    }

    private var dateText: String {
        (notes.day ?? Date()).formatted(.dateTime.weekday(.wide).day().month(.wide))
    }
}

/// One task: its color, name and rounded time on the left, its note on the right.
private struct DailyNoteRowView: View {
    let row: DailyNoteRow
    let draft: DailyNoteDraft?
    let taskColumnWidth: CGFloat
    @Environment(DailyNotesStore.self) private var notes
    @State private var isHovered = false

    var body: some View {
        HStack(alignment: .top, spacing: Spacing.large) {
            taskColumn
                .frame(width: taskColumnWidth, alignment: .leading)
            noteColumn
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, Spacing.medium)
        .padding(.horizontal, Spacing.small)
        .background(
            RoundedRectangle(cornerRadius: CornerRadius.medium)
                .fill(isHovered ? Color.primary.opacity(Emphasis.restingTint) : Color.clear)
        )
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
        .animation(Motion.standard, value: isHovered)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("daily-notes.row.\(row.taskID)")
    }

    private var taskColumn: some View {
        HStack(alignment: .top, spacing: Spacing.small) {
            // The indicator sits on the name's line.
            TaskIndicatorView(taskID: row.taskID, isRunning: row.isRunning, hasTimeToday: !row.durationText.isEmpty)
                .padding(.top, Spacing.xxSmall)
            VStack(alignment: .leading, spacing: Spacing.xxSmall) {
                HStack(spacing: Spacing.small) {
                    Text(row.name)
                        .font(TextRole.rowTitle)
                        .lineLimit(2)
                    if row.archived {
                        Text("Archived")
                            .font(TextRole.caption)
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, Spacing.xSmall)
                            .background(.quaternary, in: RoundedRectangle(cornerRadius: CornerRadius.small))
                    }
                }
                // A row from before midnight has no time today.
                if !row.durationText.isEmpty {
                    HStack(spacing: Spacing.small) {
                        Text(row.durationText)
                            .font(TextRole.duration())
                        if row.isRunning {
                            Text("running")
                                .font(TextRole.caption)
                                .foregroundStyle(Color.accentColor)
                        }
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("daily-notes.duration.\(row.taskID)")
                }
            }
        }
    }

    @ViewBuilder private var noteColumn: some View {
        if let draft {
            DailyNoteEditor(draft: draft)
        } else {
            Button {
                notes.edit(row.taskID)
            } label: {
                noteText
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!notes.notesLoaded)
            .help("Edit the note")
            .accessibilityLabel(noteAccessibilityLabel)
            .accessibilityIdentifier("daily-notes.note.\(row.taskID)")
        }
    }

    @ViewBuilder private var noteText: some View {
        if !notes.notesLoaded {
            // Until the notes load, a missing note can't be told from one that hasn't arrived.
            Text("Notes aren't loaded")
                .font(TextRole.note)
                .foregroundStyle(.tertiary)
        } else if let note = row.note {
            NoteText(note: note)
        } else {
            HStack(spacing: Spacing.small) {
                Circle()
                    .fill(ColorRole.attention)
                    .frame(width: IconSize.dot, height: IconSize.dot)
                    .accessibilityHidden(true)
                Text("What did you work on?")
                    .font(TextRole.note)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var noteAccessibilityLabel: String {
        guard notes.notesLoaded else { return "Notes aren't loaded" }
        return row.note ?? "No note yet. What did you work on?"
    }
}

/// The editor of a row's note, with the counter near the limit and the save failure under it.
private struct DailyNoteEditor: View {
    let draft: DailyNoteDraft
    @Environment(DailyNotesStore.self) private var notes

    var body: some View {
        let isFocused = notes.focusedTaskID == draft.taskID
        VStack(alignment: .trailing, spacing: Spacing.small) {
            if notes.savesToAnotherDay(draft), let day = draft.day {
                // A draft from before midnight still saves to its day.
                Text("Note for \(day.formatted(.dateTime.weekday(.wide).day().month(.wide)))")
                    .font(TextRole.caption)
                    .foregroundStyle(ColorRole.attention)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("daily-notes.draft-day")
            }
            // The editor stays enabled while the note saves, so it keeps the focus; the store keeps text typed during the
            // save as a new draft.
            NoteEditor(
                text: draft.text, setText: { notes.setDraftText($0, for: draft.taskID) }, isFocused: isFocused,
                accessibilityLabel: "Note", accessibilityIdentifier: "daily-notes.editor.\(draft.taskID)",
                minHeight: DailyNotesLayout.editorMinHeight,
                onFocusChange: { focused in
                    if focused {
                        notes.edit(draft.taskID)
                    } else {
                        notes.endEditing(draft.taskID)
                    }
                },
                onTab: { notes.editNext(after: draft.taskID) },
                onEscape: { notes.discard(draft.taskID) },
                onCommandReturn: {
                    // A save that runs already keeps it; the beep says this ⌘↩ did nothing.
                    if !notes.save(draft.taskID) { NSSound.beep() }
                }
            )
            .background(.background, in: RoundedRectangle(cornerRadius: CornerRadius.medium))
            .overlay {
                RoundedRectangle(cornerRadius: CornerRadius.medium)
                    .strokeBorder(
                        isFocused ? Color.accentColor : Color.secondary.opacity(Emphasis.halo),
                        lineWidth: isFocused ? BorderWidth.focus : BorderWidth.hairline)
            }
            if let counter = draft.counterText {
                Text(counter)
                    .font(TextRole.caption)
                    .monospacedDigit()
                    .foregroundStyle(ColorRole.attention)
                    .accessibilityLabel("\(counter) characters")
                    .accessibilityIdentifier("daily-notes.counter")
            }
            if draft.conflict {
                NoteConflictMessage { notes.reload(draft.taskID) }
            } else if let error = draft.error {
                Text(error)
                    .font(TextRole.caption)
                    .foregroundStyle(ColorRole.error)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("daily-notes.save-error")
            }
        }
    }
}

/// Tells the user that their save found a changed note, and offers to load it.
struct NoteConflictMessage: View {
    let reload: () -> Void

    var body: some View {
        HStack(spacing: Spacing.small) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(ColorRole.attention)
                .accessibilityHidden(true)
            Text("This note changed in another window or on another computer. Your text wasn't saved.")
                .font(TextRole.caption)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
            Button("Reload", action: reload)
                .controlSize(.small)
                .accessibilityIdentifier("daily-notes.reload")
        }
        .padding(Spacing.small)
        .background(
            ColorRole.attention.opacity(Emphasis.restingTint), in: RoundedRectangle(cornerRadius: CornerRadius.medium)
        )
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("daily-notes.conflict")
    }
}

/// The keys the page understands.
private struct DailyNotesKeyHints: View {
    var body: some View {
        HStack(spacing: Spacing.large) {
            KeyHint(key: "tab", action: "Next task")
            KeyHint(key: "⌘↩", action: "Save")
            KeyHint(key: "esc", action: "Discard")
        }
        .font(TextRole.caption)
        .foregroundStyle(.secondary)
        .padding(.vertical, Spacing.large)
        .accessibilityHidden(true)
    }
}

/// A day without tracked time.
private struct DailyNotesEmptyState: View {
    var body: some View {
        VStack(spacing: Spacing.small) {
            Image(systemName: "note.text")
                .font(.system(size: IconSize.emptyState))
                .foregroundStyle(.tertiary)
                .accessibilityHidden(true)
            Text("No notes to write yet")
                .font(TextRole.heading)
            Text("Each task you track today gets a line here for what you worked on.")
                .font(TextRole.detail)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, minHeight: DailyNotesLayout.emptyStateHeight)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("daily-notes.empty")
    }
}

/// Sizes of the page.
enum DailyNotesLayout {
    /// The widest task column. The note takes the rest.
    static let taskColumnWidth: CGFloat = 300
    /// The task column's share of a narrow page.
    static let taskColumnShare: CGFloat = 0.4
    /// The editor's smallest height, its inset included.
    static let editorMinHeight: CGFloat = 72 + 2 * Spacing.small
    /// The empty state sits in this much room, so it doesn't hug the divider.
    static let emptyStateHeight: CGFloat = 320
}
