import AppKit
import SwiftUI
import TrackerClient

/// "Today's notes" in the detail area: one row per task with time today, its rounded time and its note, and "Copy day",
/// which puts the rows on the pasteboard for a spreadsheet.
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
                DailyNotesHeader(previewWidth: width - 2 * Spacing.xLarge)
                    // The Copy day preview draws over the rows below the header.
                    .zIndex(1)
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
        .overlay(alignment: .bottom) {
            ToastPresenter(toast: notes.toasts.current, dismiss: notes.dismissToast)
                .padding(.bottom, Spacing.xLarge)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("daily-notes.page")
    }

    /// The task column takes a share of the page, up to its full width, so every note starts at the same place.
    private var taskColumnWidth: CGFloat {
        min(DailyNotesLayout.taskColumnWidth, width * DailyNotesLayout.taskColumnShare)
    }
}

/// The title, the date with today's total and the missing notes, and "Copy day". Hovering Copy day previews the copy
/// under the whole header, so the preview never hides a wrapped subtitle.
private struct DailyNotesHeader: View {
    /// The room the Copy day preview may take.
    let previewWidth: CGFloat
    @Environment(DailyNotesStore.self) private var notes
    @Environment(\.showsCopyDayPreview) private var alwaysShowsPreview
    @State private var hoversCopyDay = false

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
                    // Next to Copy day in a narrow column the subtitle wraps, so the missing count is never cut off.
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("daily-notes.subtitle")
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if !notes.rows.isEmpty {
                CopyDayButton(isHovered: $hoversCopyDay)
                    // A copy before the notes load would present unknown notes as missing.
                    .disabled(!notes.notesLoaded)
            }
        }
        .padding(.bottom, Spacing.large)
        // The preview draws under the header instead of in a popover: a transient popover closes on the next click
        // outside it and swallows that click, which would be the click on Copy day itself. It takes no clicks.
        .overlay(alignment: .bottomTrailing) {
            // A line with no height on the header's bottom edge, which the preview hangs from.
            Color.clear.frame(height: 0).overlay(alignment: .topTrailing) { preview }.allowsHitTesting(false)
        }
    }

    @ViewBuilder private var preview: some View {
        // The overlay checks that the notes are loaded, so notes that load while the pointer rests still preview,
        // and a reload hides the preview until they're back.
        if !notes.rows.isEmpty && ((hoversCopyDay && notes.notesLoaded) || alwaysShowsPreview) {
            DayCopyPreviewView(preview: notes.copyPreview(), maxWidth: previewWidth)
                .fixedSize()
                .background(.thickMaterial, in: RoundedRectangle(cornerRadius: CornerRadius.medium))
                .overlay {
                    RoundedRectangle(cornerRadius: CornerRadius.medium)
                        .stroke(.separator, lineWidth: BorderWidth.hairline)
                }
                // Lifts the preview off the rows, which share its background in dark mode.
                .shadow(
                    color: .black.opacity(Elevation.floatingShadowOpacity), radius: Elevation.floatingShadowRadius,
                    y: Elevation.floatingShadowOffset
                )
                .allowsHitTesting(false)
        }
    }

    private var dateText: String {
        (notes.day ?? Date()).formatted(.dateTime.weekday(.wide).day().month(.wide))
    }
}

extension EnvironmentValues {
    /// Shows the Copy day preview without a pointer, so the design snapshots can render it.
    @Entry var showsCopyDayPreview = false
}

/// Copies the day's rows. Hovering it shows the header's preview of them as spreadsheet cells.
private struct CopyDayButton: View {
    @Binding var isHovered: Bool
    @Environment(DailyNotesStore.self) private var notes

    var body: some View {
        Button {
            isHovered = false
            if let text = notes.copyDay() { TaskPasteboard.copy(text) }
        } label: {
            Label("Copy day", systemImage: "doc.on.doc")
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.large)
        .keyboardShortcut("c", modifiers: [.command, .shift])
        .help("Copy every row for a spreadsheet (⌘⇧C)")
        .accessibilityIdentifier("daily-notes.copy-day")
        .onHover { isHovered = $0 }
    }
}

/// The rows "Copy day" pastes, as cells. A missing note's cell is tinted, with a line that names the task. It fits
/// `maxWidth`: the task column gives up its width first, then the note column, which is what the preview is for. A
/// long day shows its first rows and how many more the copy holds, and the same for the lines about missing notes.
struct DayCopyPreviewView: View {
    let preview: DailyNotesCopyPreview
    let maxWidth: CGFloat

    var body: some View {
        let shown = Array(preview.rows.prefix(DayCopyPreviewLayout.maxRows))
        let hidden = preview.rows.count - shown.count
        let widths = DayCopyPreviewLayout.columnWidths(fitting: maxWidth - 2 * Spacing.large)
        VStack(alignment: .leading, spacing: Spacing.small) {
            Text(preview.heading)
                .font(TextRole.captionEmphasis)
                .foregroundStyle(.secondary)
            Grid(alignment: .topLeading, horizontalSpacing: 0, verticalSpacing: 0) {
                ForEach(Array(shown.enumerated()), id: \.offset) { _, row in
                    let cells = row.previewCells
                    GridRow {
                        cell(cells[0]).frame(width: widths.name)
                        cell(cells[1]).frame(width: widths.duration)
                        // The note shows its line breaks; the copy quotes it, so it stays in one cell.
                        cell(
                            cells[2], lines: DayCopyPreviewLayout.maxNoteLines,
                            tint: row.note == nil ? ColorRole.attention : nil
                        )
                        .frame(width: widths.note)
                    }
                }
            }
            .overlay { Rectangle().stroke(.separator, lineWidth: BorderWidth.hairline) }
            if hidden > 0 {
                Text("+\(hidden) more \(hidden == 1 ? "row" : "rows")")
                    .font(TextRole.caption)
                    .foregroundStyle(.secondary)
            }
            let missing = preview.missingLines
            ForEach(missing.prefix(DayCopyPreviewLayout.maxMissingLines), id: \.self) { line in
                missingLine(line)
            }
            if missing.count > DayCopyPreviewLayout.maxMissingLines {
                missingLine("+\(missing.count - DayCopyPreviewLayout.maxMissingLines) more without a note")
            }
        }
        .padding(Spacing.large)
        .frame(width: widths.total + 2 * Spacing.large, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("daily-notes.copy-preview")
    }

    private func missingLine(_ text: String) -> some View {
        HStack(spacing: Spacing.xSmall) {
            Circle().fill(ColorRole.attention).frame(width: IconSize.dot, height: IconSize.dot)
            Text(text)
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .font(TextRole.caption)
        .foregroundStyle(.secondary)
    }

    private func cell(_ text: String, lines: Int = 1, tint: Color? = nil) -> some View {
        Text(text)
            .font(TextRole.caption)
            .lineLimit(lines)
            .truncationMode(.tail)
            .padding(.horizontal, Spacing.small)
            .padding(.vertical, Spacing.xSmall)
            // Each cell fills its row, so the borders line up when a note takes several lines.
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(tint.map { $0.opacity(Emphasis.restingTint) } ?? Color.clear)
            .border(.separator, width: BorderWidth.hairline)
    }
}

enum DayCopyPreviewLayout {
    /// The widest task column. Long names end in an ellipsis.
    static let nameWidth: CGFloat = 180
    static let durationWidth: CGFloat = 72
    /// The widest note column. Long notes end in an ellipsis.
    static let noteWidth: CGFloat = 260
    /// The narrowest a shrinking column gets.
    static let minimumColumnWidth: CGFloat = 64
    /// The rows the preview shows before it counts the rest, so it fits the smallest window.
    static let maxRows = 5
    /// The lines of a note the preview shows before it ends in an ellipsis.
    static let maxNoteLines = 3
    /// The lines about missing notes the preview shows at most.
    static let maxMissingLines = 3

    /// The column widths that fit `width`: the task column shrinks first, then the note column.
    static func columnWidths(fitting width: CGFloat) -> (
        name: CGFloat, duration: CGFloat, note: CGFloat, total: CGFloat
    ) {
        let name = min(nameWidth, max(minimumColumnWidth, width - durationWidth - noteWidth))
        let note = min(noteWidth, max(minimumColumnWidth, width - durationWidth - name))
        return (name, durationWidth, note, name + durationWidth + note)
    }
}

/// One task: its color, name and rounded time on the left, its note on the right. Hovering shows the copy button, which
/// copies the time and note; right-clicking it offers the other copies.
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
            Button {
                copy(.timeAndNote)
            } label: {
                Image(systemName: "doc.on.doc")
            }
            .buttonStyle(.icon(.compact))
            // Hidden, the button must not take keyboard focus and copy a row nobody sees. The row's accessibility
            // actions copy without hovering.
            .disabled(!isHovered || !canCopy)
            .opacity(isHovered ? 1 : 0)
            // Only the button has the menu: the note's editor has its own.
            .contextMenu {
                ForEach(RowCopyFormat.allCases, id: \.self) { format in
                    Button(format.title) { copy(format) }
                        .disabled(!canCopy(format))
                        .accessibilityIdentifier("daily-notes.copy-row.\(row.taskID).\(format)")
                }
            }
            .help("Copy the time and note. Right-click for more.")
            .accessibilityLabel("Copy the time and note of \(row.name)")
            .accessibilityIdentifier("daily-notes.copy-row.\(row.taskID)")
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
        .accessibilityActions {
            ForEach(RowCopyFormat.allCases.filter(canCopy), id: \.self) { format in
                Button(format.title) { copy(format) }
            }
        }
    }

    /// A row from before midnight isn't part of today's copy.
    private var canCopy: Bool { notes.notesLoaded && !row.durationText.isEmpty }

    /// Copying the note alone needs a note.
    private func canCopy(_ format: RowCopyFormat) -> Bool {
        canCopy && (format != .note || row.note != nil)
    }

    private func copy(_ format: RowCopyFormat) {
        if let text = notes.copyRowText(taskID: row.taskID, as: format) { TaskPasteboard.copy(text) }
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
            .frame(minHeight: DailyNotesLayout.editorMinHeight, alignment: .topLeading)
            .padding(Spacing.small)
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
            KeyHint(key: "⌘⇧C", action: "Copy day")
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
    static let editorMinHeight: CGFloat = 72
    /// The empty state sits in this much room, so it doesn't hug the divider.
    static let emptyStateHeight: CGFloat = 320
}
