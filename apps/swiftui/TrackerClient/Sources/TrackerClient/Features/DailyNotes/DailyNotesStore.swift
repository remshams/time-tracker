import Foundation
import Observation

/// Holds today's notes for the whole app: the rows of "Today's notes", the drafts being written, and the copy texts
/// (ADR 0047).
///
/// The rows are the tasks with time today, in the order of `DailyTotalsStore.shares`: most time first, then by name.
/// Archived tasks stay in the list. The store reads the shares, the catalog's tasks and the running worklog, so it
/// refreshes after `DailyTotalsStore` on each task list and each `DisplayClock` tick. Each row holds its rounded
/// duration, which changes only every few minutes, so a tick doesn't redraw the page.
///
/// The notes load when the day changes, when the page or the Quick Track list opens, and after a save. A failed read
/// shows its message and keeps the notes it had. Without a notes client, nothing loads and the progress stays hidden.
@Observable
public final class DailyNotesStore: ChangeGuardedStore {
    /// Whether the detail area shows "Today's notes" instead of the selected task.
    public private(set) var isPageOpen = false
    /// The local date of the rows and notes, `YYYY-MM-DD`.
    public private(set) var date: String?
    /// The start of that day, for the page's subtitle.
    public private(set) var day: Date?
    public private(set) var rows: [DailyNoteRow] = []
    public private(set) var summary = DailyNotesSummary.empty
    /// The stored note of each task that has one on `date`.
    public private(set) var notes: [String: String] = [:]
    /// Whether `notes` holds the notes of `date`.
    public private(set) var notesLoaded = false
    /// Why the last read failed, as the tracker reported it.
    public private(set) var loadError: String?
    /// The drafts by task. A row with a draft shows the editor.
    public private(set) var drafts: [String: DailyNoteDraft] = [:]
    /// The row whose editor has keyboard focus.
    public private(set) var focusedTaskID: String?
    /// The confirmation after a copy from the page.
    public private(set) var toasts = Toasts()
    private let client: (any DailyNotesClient)?
    private let clock: any TrackerClock
    private let catalog: TaskCatalogStore
    private let tracking: TrackingStore
    private let dailyTotals: DailyTotalsStore
    private let taskCopying: TaskCopying
    @ObservationIgnored private var revision = 0
    /// Receives a failed read, so that `TrackerSync` can recover the connection. `TrackerFeatures` sets it. A failed
    /// save doesn't report: it needs no recovery read (ADR 0047), and the draft shows its message.
    @ObservationIgnored var recordReadFailure: @MainActor (Error) -> Void = { _ in }

    init(
        client: (any DailyNotesClient)?, clock: any TrackerClock, catalog: TaskCatalogStore, tracking: TrackingStore,
        dailyTotals: DailyTotalsStore, taskCopying: TaskCopying, displayClock: DisplayClock
    ) {
        self.client = client
        self.clock = clock
        self.catalog = catalog
        self.tracking = tracking
        self.dailyTotals = dailyTotals
        self.taskCopying = taskCopying
        // `DailyTotalsStore` registered first, so its shares are current when this runs.
        displayClock.onTick { [weak self] in self?.refresh() }
    }

    // MARK: Page

    /// Shows "Today's notes" in the detail area and reloads the notes, which another window or computer may have
    /// changed.
    public func openPage() {
        set(\.isPageOpen, true)
        // A toast whose page closed before it hid would show again.
        set(\.toasts, toasts.cleared())
        if !refresh() { load() }
    }

    /// Shows the selected task again. Drafts stay.
    public func closePage() {
        set(\.isPageOpen, false)
    }

    // MARK: Store updates

    /// Refreshes the rows from a loaded task list. `TrackerSync` calls this after `DailyTotalsStore` took the list.
    func acceptTaskList() {
        refresh()
    }

    /// Forgets the previous connection's drafts and drops its pending read. Without a date, the task list that
    /// `TrackerSync` hands in right after this drops the notes and loads the new connection's.
    func acceptConnection() {
        revision += 1
        set(\.drafts, [:])
        set(\.focusedTaskID, nil)
        set(\.date, nil)
    }

    /// Updates the rows and, when a new day started, switches to it and loads its notes. While a draft is open the
    /// page keeps its day, so the draft's row stays; the switch follows once the drafts are saved or discarded.
    /// Returns whether it started a load.
    @discardableResult
    func refresh() -> Bool {
        var loads = false
        let currentDay = dailyTotals.day
        let currentDate = currentDay.map { Self.dateText($0.start, calendar: dailyTotals.calendar) }
        // Before the connection sent a task list there's nothing to read the notes from.
        if currentDate != date && catalog.loaded {
            guard drafts.isEmpty || date == nil else { return false }
            set(\.date, currentDate)
            set(\.day, currentDay?.start)
            set(\.notes, [:])
            set(\.notesLoaded, false)
            set(\.loadError, nil)
            loads = load()
        }
        let tasks = Dictionary(catalog.tasks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let runningID = tracking.active?.taskId
        let rows = dailyTotals.shares.map { share in
            DailyNoteRow(
                taskID: share.taskID, name: share.name, archived: tasks[share.taskID]?.archived ?? false,
                durationText: DayCopyFormatter.duration(TimeInterval(share.seconds)),
                isRunning: share.taskID == runningID, note: notes[share.taskID])
        }
        set(\.rows, rows)
        set(
            \.summary,
            DailyNotesSummary(
                total: rows.count, written: rows.count { $0.note != nil },
                durationText: dailyTotals.dayTotal.map(DayCopyFormatter.duration), notesLoaded: notesLoaded))
        return loads
    }

    /// Loads the notes of the shown day. A result for an older request or another day is dropped. Returns whether it
    /// sent a request.
    @discardableResult
    public func load() -> Bool {
        guard let client, let date else { return false }
        revision += 1
        Task { [weak self, revision] in
            let result: Result<[DailyNote], Error>
            do {
                result = .success(try await client.dailyNotes(date: date))
            } catch {
                result = .failure(error)
            }
            self?.finishLoad(result, date: date, revision: revision)
        }
        return true
    }

    private func finishLoad(_ result: Result<[DailyNote], Error>, date: String, revision: Int) {
        guard revision == self.revision, date == self.date else { return }
        switch result {
        case .success(let loaded):
            var notes: [String: String] = [:]
            for note in loaded where note.date == date {
                if let text = note.text { notes[note.taskId] = text }
            }
            set(\.notes, notes)
            set(\.notesLoaded, true)
            set(\.loadError, nil)
        case .failure(let error):
            set(\.loadError, error.localizedDescription)
            recordReadFailure(error)
        }
        refresh()
    }

    // MARK: Editing

    /// Opens the editor of a row. A draft for another row is saved when it changed and dropped when it didn't.
    public func edit(_ taskID: String) {
        guard focusedTaskID != taskID else { return }
        if let previous = focusedTaskID { leave(previous) }
        startDraft(taskID)
        set(\.focusedTaskID, taskID)
    }

    /// Starts a draft from the stored note, unless the task already has one, such as after a conflict.
    func startDraft(_ taskID: String) {
        guard drafts[taskID] == nil, let date else { return }
        let note = notes[taskID]
        drafts[taskID] = DailyNoteDraft(taskID: taskID, date: date, expectedText: note, text: note ?? "")
    }

    /// Saves the focused draft and opens the editor of the next row, or of the previous one with `backwards`. From the
    /// last row it only saves.
    public func editNext(after taskID: String, backwards: Bool = false) {
        let ids = rows.map(\.taskID)
        let index = ids.firstIndex(of: taskID).map { $0 + (backwards ? -1 : 1) }
        if let index, ids.indices.contains(index) {
            edit(ids[index])
        } else {
            leave(taskID)
            if focusedTaskID == taskID { set(\.focusedTaskID, nil) }
        }
    }

    /// The editor lost keyboard focus to something other than another row. An unchanged draft closes; a changed one
    /// stays open with its text.
    public func endEditing(_ taskID: String) {
        if focusedTaskID == taskID { set(\.focusedTaskID, nil) }
        if let draft = drafts[taskID], draft.isUnchanged, !draft.isSaving, !draft.conflict {
            drafts.removeValue(forKey: taskID)
            refresh()
        }
    }

    public func setDraftText(_ text: String, for taskID: String) {
        guard var draft = drafts[taskID], draft.text != text else { return }
        draft.text = text
        draft.error = nil
        drafts[taskID] = draft
    }

    /// Esc: drops the draft and shows the stored note.
    @discardableResult
    public func discard(_ taskID: String) -> Bool {
        removeDraft(taskID)
        return refresh()
    }

    /// Drops a draft whose save found a changed note and loads the stored notes.
    public func reload(_ taskID: String) {
        if !discard(taskID) { load() }
    }

    /// ⌘↩: saves the draft.
    public func save(_ taskID: String) {
        Task { [weak self] in await self?.saveDraft(taskID) }
    }

    /// Saves a changed draft and saves nothing for an unchanged one.
    private func leave(_ taskID: String) {
        guard let draft = drafts[taskID], !draft.isSaving, !draft.conflict else { return }
        if draft.isUnchanged {
            drafts.removeValue(forKey: taskID)
        } else {
            save(taskID)
        }
    }

    /// Saves the draft for the day it was started on. Text equal to the note the user started from sends nothing.
    /// On success the draft closes and the notes reload; when the user kept typing during the save, the draft stays
    /// open with the saved note as its new reviewed text. A changed note keeps the text and marks the conflict, and
    /// another failure keeps the text and shows the tracker's message. Returns whether the note is stored.
    @discardableResult
    func saveDraft(_ taskID: String) async -> Bool {
        guard var draft = drafts[taskID], !draft.isSaving, let client else { return false }
        let text = DailyNoteText.normalized(draft.text)
        if draft.isUnchanged {
            removeDraft(taskID)
            refresh()
            return true
        }
        if DailyNoteText.isTooLong(text) {
            draft.error = DailyNoteText.limitMessage
            drafts[taskID] = draft
            return false
        }
        draft.isSaving = true
        draft.conflict = false
        draft.error = nil
        drafts[taskID] = draft
        do {
            let saved = try await client.saveDailyNote(
                taskID: taskID, date: draft.date, expectedText: draft.expectedText, text: text.isEmpty ? nil : text,
                occurredAt: formatTimestamp(clock.now))
            if saved.date == date {
                var notes = notes
                notes[taskID] = saved.text
                set(\.notes, notes)
            }
            if let current = drafts[taskID], DailyNoteText.normalized(current.text) != text {
                drafts[taskID] = DailyNoteDraft(
                    taskID: taskID, date: draft.date, expectedText: saved.text, text: current.text)
            } else {
                removeDraft(taskID)
            }
            // A save after midnight was the last thing that kept the previous day, so this may switch to the new one,
            // which loads its notes.
            if !refresh() { load() }
            return true
        } catch {
            guard var current = drafts[taskID] else { return false }
            current.isSaving = false
            if (error as? BridgeFailure)?.kind == BridgeFailure.noteChangedKind {
                current.conflict = true
            } else {
                current.error = error.localizedDescription
            }
            drafts[taskID] = current
            return false
        }
    }

    private func removeDraft(_ taskID: String) {
        drafts.removeValue(forKey: taskID)
        if focusedTaskID == taskID { set(\.focusedTaskID, nil) }
    }

    // MARK: Copying

    /// The rows "Copy day" copies. A running task's time is measured now.
    func copyRows() -> [DayCopyRow] {
        rows.map(copyRow)
    }

    private func copyRow(_ row: DailyNoteRow) -> DayCopyRow {
        let duration = taskCopying.dailyDuration(taskID: row.taskID).map(DayCopyFormatter.duration)
        return DayCopyRow(name: row.name, duration: duration ?? row.durationText, note: notes[row.taskID])
    }

    /// What "Copy day" would copy, for its preview.
    public func copyPreview() -> DailyNotesCopyPreview {
        DailyNotesCopyPreview(rows: copyRows())
    }

    /// The text "Copy day" puts on the pasteboard, or `nil` on a day without tracked time. Shows its toast.
    public func copyDay() -> String? {
        let rows = copyRows()
        guard !rows.isEmpty else { return nil }
        let missing = rows.count { $0.note == nil }
        let without = missing == 0 ? "" : ", \(missing) without a note"
        set(
            \.toasts,
            toasts.showing("Copied \(rowCount(rows.count))\(without). Paste into Numbers with a cell selected."))
        return DayCopyFormatter.day(rows)
    }

    /// The row a task copies, or `nil` for a task without time today. Quick Track copies through this too and shows
    /// its own toast.
    public func copyRow(taskID: String) -> DayCopyRow? {
        rows.first { $0.taskID == taskID }.map(copyRow)
    }

    /// The text a row's copy button puts on the pasteboard, or `nil` for a task without time today. Shows its toast.
    public func copyRowText(taskID: String) -> String? {
        guard let row = copyRow(taskID: taskID) else { return nil }
        set(\.toasts, toasts.showing("Copied \(row.name)."))
        return row.text
    }

    /// Hides the toast once it has shown, unless a newer one replaced it.
    public func dismissToast(_ toast: Toast) {
        set(\.toasts, toasts.dismissing(toast))
    }

    /// The local calendar date of `date` as `YYYY-MM-DD`.
    static func dateText(_ date: Date, calendar: Calendar) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }
}
