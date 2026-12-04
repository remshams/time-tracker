import Foundation
import Observation

/// Holds the Quick Track dialog: whether it shows, the search text, the search result and the highlighted row. It
/// starts and stops tracking from the dialog.
///
/// The dialog reads `content`, which reads the stores through `QuickTrackSources`, so its durations keep ticking. Each
/// search runs through the client, which ranks tasks with the application's search rule. A result for an older
/// query is dropped.
@Observable
public final class QuickTrackStore: ChangeGuardedStore {
    public private(set) var isPresented = false
    public private(set) var query = ""
    private(set) var results: [String] = []
    private(set) var highlight: QuickTrackHighlight?
    private(set) var searchError: String?
    private(set) var createError: String?
    /// Whether a create request from the "Create and start" row is running.
    public private(set) var isCreating = false
    /// Whether a search for the current query is still running.
    public private(set) var isSearching = false
    /// The task whose note card the user opened. The card shows only while that task has a row today.
    private(set) var cardTaskID: String?
    /// The confirmation after a copy from the dialog.
    public private(set) var toasts = Toasts()
    @ObservationIgnored private var revision = 0
    /// Counts the openings, so a create request that ends after the dialog closed doesn't touch a later opening.
    @ObservationIgnored private var session = 0
    /// Return pressed while a search ran. It runs once the result arrives, so it acts on the current query's match.
    @ObservationIgnored private var activatesAfterSearch = false
    /// Reports to `TrackerSync` whether the dialog shows. `TrackerFeatures` sets it.
    @ObservationIgnored var setVisible: @MainActor (Bool) -> Void = { _ in }
    /// Called when Return can't act on the highlighted row, so the app can beep.
    @ObservationIgnored public var onReject: @MainActor () -> Void = {}
    private let client: any TrackerClient
    private let clock: any TrackerClock
    private let sources: QuickTrackSources
    private let taskCopying: TaskCopying
    private let tracking: TrackingStore
    private let dailyNotes: DailyNotesStore
    private let reloadAfterWrite: @MainActor (_ then: () -> Void) async -> Void

    init(
        client: any TrackerClient, clock: any TrackerClock, sources: QuickTrackSources, taskCopying: TaskCopying,
        tracking: TrackingStore, dailyNotes: DailyNotesStore,
        reloadAfterWrite: @escaping @MainActor (_ then: () -> Void) async -> Void
    ) {
        self.client = client
        self.clock = clock
        self.sources = sources
        self.taskCopying = taskCopying
        self.tracking = tracking
        self.dailyNotes = dailyNotes
        self.reloadAfterWrite = reloadAfterWrite
    }

    public var content: QuickTrackContent {
        QuickTrackContent(
            sources.read(), query: query, results: results, highlight: highlight,
            messages: [searchError, createError].compactMap { $0 }, isCreating: isCreating)
    }

    /// Shows the dialog with an empty search and nothing highlighted.
    public func open() {
        guard !isPresented else { return }
        set(\.query, "")
        set(\.highlight, nil)
        set(\.searchError, nil)
        set(\.createError, nil)
        set(\.cardTaskID, nil)
        set(\.toasts, toasts.cleared())
        activatesAfterSearch = false
        session += 1
        isPresented = true
        setVisible(true)
        search()
        // The list shows which tasks still need a note, which another window or computer may have written.
        dailyNotes.load()
    }

    public func close() {
        guard isPresented else { return }
        isPresented = false
        // An open card's draft stays with the notes, so the page or the next card shows it again.
        set(\.cardTaskID, nil)
        activatesAfterSearch = false
        // A late result is dropped.
        revision += 1
        set(\.isSearching, false)
        setVisible(false)
    }

    /// Changes the search text. The first match gets the highlight once the result arrives.
    public func setQuery(_ value: String) {
        guard isPresented, value != query else { return }
        query = value
        set(\.highlight, nil)
        set(\.createError, nil)
        activatesAfterSearch = false
        search()
    }

    /// Esc clears the search text, or closes the dialog when the text is empty.
    public func cancel() {
        if query.isEmpty { close() } else { setQuery("") }
    }

    public func moveHighlight(down: Bool) {
        guard isPresented else { return }
        set(\.highlight, content.movingHighlight(down: down))
    }

    /// Highlights a row, for example when the pointer clicks it.
    public func highlight(_ row: QuickTrackHighlight) {
        guard isPresented else { return }
        set(\.highlight, row)
    }

    /// Runs Return: starts the highlighted task or stops the running one, then closes the dialog. Calls `onReject`
    /// when the highlighted row can't act right now. While a search for a typed query runs, Return waits for its
    /// result, so it acts on the current query's first match.
    public func activate() {
        guard isPresented else { return }
        if isSearching && !QuickTrackContent.isBlank(query) {
            activatesAfterSearch = true
            return
        }
        runHighlightedRow()
    }

    /// Runs a clicked row right away. The row is on screen, so a running search doesn't change what it does.
    public func activate(_ row: QuickTrackHighlight) {
        guard isPresented else { return }
        activatesAfterSearch = false
        // The click comes from an earlier render; a row a newer search or reload removed isn't run.
        guard content.hasRow(row) else { return onReject() }
        set(\.highlight, row)
        runHighlightedRow()
    }

    private func runHighlightedRow() {
        let content = content
        guard !isCreating else { return onReject() }
        if content.highlight == .create {
            guard content.canCreate, let name = content.createName else { return onReject() }
            create(name)
        } else if performHighlightedAction(content) {
            close()
        } else {
            onReject()
        }
    }

    /// Creates a task named `name`, reloads the task list and starts the new task, then closes the dialog. A rejected
    /// name, or a new task that doesn't start, keeps the dialog open with the error and the search text.
    private func create(_ name: String) {
        if let message = TaskNameEditingPolicy.transportError(name) {
            set(\.createError, message)
            return onReject()
        }
        set(\.isCreating, true)
        set(\.createError, nil)
        let occurredAt = formatTimestamp(clock.now)
        Task { [weak self, session] in
            guard let self else { return }
            do {
                let created = try await client.createTask(name: name, occurredAt: occurredAt).task
                await reloadAfterWrite({})
                guard sources.availability.canStart(taskID: created.id) else {
                    return keepOpenAfterFailedStart(of: created, in: session)
                }
                tracking.startTracking(taskID: created.id) { [weak self] in
                    guard let self else { return }
                    if tracking.active?.taskId == created.id {
                        set(\.isCreating, false)
                        if session == self.session { close() }
                    } else {
                        keepOpenAfterFailedStart(of: created, in: session)
                    }
                }
            } catch {
                showCreateError(writeFailure(error).localizedDescription, in: session)
                await reloadAfterWrite({})
                // An uncertain failure may still have created the task; searching again lists it if it exists.
                if isPresented && session == self.session { search() }
                // Return stays blocked until the search runs, so it can't create the same task twice.
                set(\.isCreating, false)
            }
        }
    }

    /// Ends a create whose new task didn't start: searches again, because the last search ran before the task
    /// existed, and shows the error. A successful start closes the dialog without searching, so the new task never
    /// shows as a highlighted row before the dialog closes.
    private func keepOpenAfterFailedStart(of created: TaskItem, in session: Int) {
        set(\.isCreating, false)
        if isPresented && session == self.session { search() }
        showCreateError("Created \(created.name), but tracking couldn't start.", in: session)
    }

    /// Shows a create error only in the opening that sent the request.
    private func showCreateError(_ message: String, in session: Int) {
        guard isPresented, session == self.session else { return }
        set(\.createError, message)
    }

    /// The value a copy action copies for `taskID`, or for the highlighted row when `taskID` is `nil`. The header
    /// copies the running task. Returns `nil` when there's nothing to copy, such as a duration of a task without time
    /// today.
    public func copyValue(_ action: TaskCopyAction, taskID: String? = nil) -> String? {
        guard isPresented, let id = taskID ?? highlightedTaskID else { return nil }
        return taskCopying.value(action, taskID: id)
    }

    // MARK: Notes

    /// The task whose note card shows in place of the list, or `nil` while the list shows. A card whose row left today's
    /// notes, such as after a connection change, gives way to the list.
    public var noteTaskID: String? {
        guard let cardTaskID, dailyNotes.rows.contains(where: { $0.taskID == cardTaskID }),
            dailyNotes.drafts[cardTaskID] != nil
        else { return nil }
        return cardTaskID
    }

    /// The note card's values, or `nil` while the list shows.
    public var noteCard: QuickTrackNoteCard? {
        guard let taskID = noteTaskID, let row = dailyNotes.rows.first(where: { $0.taskID == taskID }) else {
            return nil
        }
        let draft = dailyNotes.drafts[taskID]
        let savesToDay = draft.flatMap { dailyNotes.savesToAnotherDay($0) ? $0.day : nil }
        let text = draft?.text ?? row.note ?? ""
        let normalized = DailyNoteText.normalized(text)
        let preview = DayCopyRow(
            name: row.name, duration: row.durationText, note: normalized.isEmpty ? nil : normalized)
        return QuickTrackNoteCard(
            taskID: taskID, name: row.name, durationText: row.durationText, text: text,
            copiesAs: savesToDay == nil ? preview.previewText(.timeAndNote) : nil, counterText: draft?.counterText,
            savesToDay: savesToDay,
            isSaving: draft?.isSaving ?? false, conflict: draft?.conflict ?? false, error: draft?.error)
    }

    /// ⌘E: opens the note card of the highlighted task, or the running task from the header. Calls `onReject` for a
    /// task without time today, which has no row to note, and while the notes haven't loaded.
    public func openNote() {
        guard isPresented, noteTaskID == nil else { return }
        guard let taskID = highlightedTaskID, dailyNotes.rows.contains(where: { $0.taskID == taskID }),
            dailyNotes.startDraft(taskID)
        else { return onReject() }
        set(\.cardTaskID, taskID)
    }

    public func setNoteText(_ text: String) {
        guard let noteTaskID else { return }
        dailyNotes.setDraftText(text, for: noteTaskID)
    }

    /// Esc on the card: drops the draft and shows the list again. Does nothing while the note saves, so a failed save
    /// keeps its card and text.
    public func closeNote() {
        guard let noteTaskID, dailyNotes.drafts[noteTaskID]?.isSaving != true else { return }
        dailyNotes.discard(noteTaskID)
        set(\.cardTaskID, nil)
    }

    /// Reload on the card after a conflict: drops the draft, loads the stored notes and shows the list again.
    public func reloadNote() {
        guard let noteTaskID, dailyNotes.drafts[noteTaskID]?.isSaving != true else { return }
        dailyNotes.reload(noteTaskID)
        set(\.cardTaskID, nil)
    }

    /// ⌘↩ on the card: saves the note and shows the list again. A failed save keeps the card with its message.
    /// Returns `false` when there's nothing to send right now, such as while the note saves, so the app can beep.
    @discardableResult
    public func saveNote() -> Bool {
        guard let noteTaskID, dailyNotes.drafts[noteTaskID]?.isSaving != true else { return false }
        Task { [weak self] in _ = await self?.saveNoteNow() }
        return true
    }

    /// ⌘D on the card: saves the note, then returns its time and note to copy. Returns `nil` when the save failed, and
    /// for a note that saves to an earlier day, whose row today's copy doesn't hold.
    public func saveNoteAndCopy() async -> String? {
        guard let taskID = noteTaskID, noteCard?.savesToDay == nil, await saveNoteNow() else { return nil }
        return copyRow(taskID: taskID)
    }

    private func saveNoteNow() async -> Bool {
        guard let taskID = noteTaskID else { return false }
        // A saved draft closes, and its card with it; one that changed during the save stays open with its card.
        return await dailyNotes.saveDraft(taskID)
    }

    /// ⌘D in the list: the highlighted task's time and note, as a row's copy button copies them, or `nil` for a task
    /// without time today.
    public func copyNoteRow() -> String? {
        guard isPresented, noteTaskID == nil, let taskID = highlightedTaskID else { return nil }
        return copyRow(taskID: taskID)
    }

    /// Copies the task's time and note through the notes store and confirms it in the dialog's toast.
    private func copyRow(taskID: String) -> String? {
        guard let row = dailyNotes.copyRow(taskID: taskID) else { return nil }
        set(\.toasts, toasts.showing(RowCopyFormat.timeAndNote.toast(taskName: row.name)))
        return row.text(.timeAndNote)
    }

    /// Hides the toast once it has shown, unless a newer one replaced it.
    public func dismissToast(_ toast: Toast) {
        set(\.toasts, toasts.dismissing(toast))
    }

    private var highlightedTaskID: String? {
        switch content.highlight {
        case .task(let id): return id
        case .header: return tracking.active?.taskId
        case .create, nil: return nil
        }
    }

    private func performHighlightedAction(_ content: QuickTrackContent) -> Bool {
        switch content.highlight {
        case .header:
            guard content.header.canStop, let worklogID = tracking.active?.id else { return false }
            tracking.stopTracking(worklogID: worklogID)
        case .task(let taskID):
            guard content.tasks.first(where: { $0.id == taskID })?.canStart == true else { return false }
            tracking.startTracking(taskID: taskID)
        case .create, nil:
            return false
        }
        return true
    }

    private func search() {
        revision += 1
        set(\.isSearching, true)
        let query = TaskNameEditingPolicy.normalized(query)
        Task { [weak self, revision] in
            guard let self else { return }
            do {
                let found = try await client.searchTasks(query: query)
                finishSearch(revision: revision, results: found, error: nil)
            } catch {
                finishSearch(revision: revision, results: [], error: "Search failed: \(error.localizedDescription)")
            }
        }
    }

    private func finishSearch(revision: Int, results: [String], error: String?) {
        guard isPresented, revision == self.revision else { return }
        set(\.results, results)
        set(\.searchError, error)
        set(\.isSearching, false)
        let runsPendingReturn = activatesAfterSearch
        activatesAfterSearch = false
        // A failed search leaves only the create row, so a pending Return must not create a task from it.
        if runsPendingReturn && error == nil { activate() }
    }
}

/// The Quick Track note card: the task, its rounded time, the editor's text and the copy preview.
public struct QuickTrackNoteCard: Equatable, Sendable {
    public let taskID: String
    public let name: String
    public let durationText: String
    public let text: String
    /// The time and note ⌘D copies, with an arrow between the cells, such as "1h 30m ⇥ Reviewed the PR", or `nil` for
    /// a note that saves to an earlier day, which ⌘D doesn't copy. The note keeps its line breaks.
    public let copiesAs: String?
    public let counterText: String?
    /// The day the note saves to when it was started before midnight, or `nil` for today.
    public let savesToDay: Date?
    public let isSaving: Bool
    public let conflict: Bool
    public let error: String?
}
