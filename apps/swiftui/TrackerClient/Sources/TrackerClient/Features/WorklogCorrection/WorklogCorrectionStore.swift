import Foundation
import Observation

/// Holds the worklog correction dialog and sends its request.
///
/// The sheet and the worklog menus read this store from the SwiftUI environment. Closing leaves the content in
/// place, because SwiftUI renders the sheet during its dismissal animation. `open` replaces it.
@Observable
public final class WorklogCorrectionStore {
    public private(set) var isPresented = false {
        didSet {
            gate.update(self, isShown: isPresented)
            if !isPresented { gapReads.reset() }
        }
    }
    public private(set) var taskName = ""
    public private(set) var isSubmitting = false
    public private(set) var error: String?
    public private(set) var original: WorklogItem?
    /// The edited worklog's whole seconds, from the Rust core's preview of the draft, or `nil` while the worklog runs
    /// or the draft has no positive duration.
    public private(set) var durationSeconds: Int?
    private var draftStart = Date(timeIntervalSince1970: 0)
    private var draftEnd: Date?
    /// The draft's changed times as the Rust core stores them, or `nil` until it answered for this draft.
    private var closedGaps: WorklogGapTimes?
    private var calendar = Calendar(identifier: .gregorian)

    private let client: any TrackerClient
    private let rules: any WorklogRules
    private let clock: any TrackerClock
    private let catalog: TaskCatalogStore
    private let gate: PresentationGate
    private let gapReads = LatestRequest()
    private let reloadAfterWrite: @MainActor () async -> Void

    init(
        client: any TrackerClient, rules: any WorklogRules, clock: any TrackerClock, catalog: TaskCatalogStore,
        tracking: TrackingStore, gate: PresentationGate, reloadAfterWrite: @escaping @MainActor () async -> Void
    ) {
        self.client = client
        self.rules = rules
        self.clock = clock
        self.catalog = catalog
        self.gate = gate
        self.reloadAfterWrite = reloadAfterWrite
        // The loop ends at the first change after the store is released.
        Task { [weak self, tracking] in
            for await stopped in Observations({ tracking.lastStopped }) {
                guard let self else { return }
                if let stopped { acceptStopped(stopped) }
            }
        }
    }

    public var canEdit: Bool { isPresented && !isSubmitting }

    public var canSubmit: Bool { canEdit && (changedStart != nil || changedEnd != nil) }

    /// The draft start: the original start while it stays in its minute, otherwise the chosen minute.
    public var start: Date { changedStart ?? parseTimestamp(original?.start) ?? draftStart }

    /// The draft end, or `nil` while the worklog runs.
    public var end: Date? { changedEnd ?? parseTimestamp(original?.end) }

    /// The start and the end that Save stores. They can differ from the shown minutes by seconds, when the task's
    /// neighboring worklog ends or starts there. The date fields don't get them, because a new value could interrupt
    /// typing.
    public var storedStart: Date { parseTimestamp(closedGaps?.start) ?? start }
    public var storedEnd: Date? { parseTimestamp(closedGaps?.end) ?? end }

    public var timezone: TimeZone { calendar.timeZone }

    /// Opens `worklog` with the times the correction expects, as the history or the day overview shows it.
    public func open(worklog: WorklogItem, timezone: TimeZone = .current) {
        guard gate.canPresent, let start = parseTimestamp(worklog.start),
            worklog.end == nil || parseTimestamp(worklog.end) != nil
        else { return }
        original = worklog
        taskName = catalog.tasks.first { $0.id == worklog.taskId }?.name ?? "Unknown task"
        draftStart = start
        draftEnd = parseTimestamp(worklog.end)
        calendar.timeZone = timezone
        error = nil
        isPresented = true
        previewDraft()
    }

    public func setStart(_ value: Date) {
        guard canEdit else { return }
        draftStart = minute(value)
        error = nil
        previewDraft()
    }

    public func setEnd(_ value: Date) {
        guard canEdit, original?.end != nil else { return }
        draftEnd = minute(value)
        error = nil
        previewDraft()
    }

    /// Shows the end of the open worklog after this app stopped it, and keeps the draft start. The expected start stays
    /// the one the dialog opened with, so the server still refuses a start that changed elsewhere.
    func acceptStopped(_ worklog: WorklogItem) {
        guard isPresented, let original, original.id == worklog.id else { return }
        self.original = WorklogItem(
            id: original.id, taskId: original.taskId, start: original.start, end: worklog.end)
        previewDuration()
    }

    public func cancel() {
        guard !isSubmitting else { return }
        isPresented = false
    }

    public func submit() {
        guard canSubmit, let original else { return }
        let now = clock.now
        guard checkedTimes(at: now) != nil else { return }
        isSubmitting = true
        error = nil
        Task { [weak self] in
            guard let self else { return }
            // Save can come before the preview's answer. Without one, the write decides about the chosen minutes
            // (ADR 0048).
            if closedGaps == nil, let times = try? await closeGaps(of: original) { showClosedGaps(times) }
            guard let (replacementStart, replacementEnd) = checkedTimes(at: now) else {
                isSubmitting = false
                return
            }
            do {
                _ = try await client.correctWorklog(
                    expected: original, replacementStart: replacementStart, replacementEnd: replacementEnd,
                    occurredAt: formatTimestamp(now))
                isPresented = false
            } catch {
                self.error = writeFailure(error).localizedDescription
            }
            isSubmitting = false
            await reloadAfterWrite()
        }
    }

    /// The times to send, or `nil` after showing why the draft can't be saved at `now`.
    private func checkedTimes(at now: Date) -> (start: String, end: String?)? {
        do {
            let preview = try preview(at: now)
            if preview.problem == nil, let start = preview.start { return (start, preview.end) }
            error = preview.message ?? "The times can't be read."
        } catch {
            self.error = error.localizedDescription
        }
        return nil
    }

    private func closeGaps(of original: WorklogItem) async throws -> WorklogGapTimes {
        try await client.closeWorklogGaps(
            worklog: original, start: changedStart.map(formatTimestamp), end: changedEnd.map(formatTimestamp))
    }

    private func minute(_ date: Date) -> Date {
        let second = calendar.component(.second, from: date)
        let interval = date.timeIntervalSinceReferenceDate
        let fraction = interval - floor(interval)
        return date.addingTimeInterval(-Double(second) - fraction)
    }

    /// The chosen start minute, or `nil` while the draft stays in the original start's minute.
    private var changedStart: Date? {
        guard let original, let date = parseTimestamp(original.start), minute(draftStart) == minute(date) else {
            return minute(draftStart)
        }
        return nil
    }

    /// The chosen end minute, or `nil` while the worklog runs or the draft stays in the original end's minute.
    private var changedEnd: Date? {
        guard let draftEnd else { return nil }
        if let date = parseTimestamp(original?.end), minute(draftEnd) == minute(date) { return nil }
        return minute(draftEnd)
    }

    /// Asks the Rust core to check the draft at `now` with the correction write's rules. An unchanged time keeps the
    /// original value.
    private func preview(at now: Date) throws -> WorklogCorrectionPreview {
        guard let original else { throw BridgeFailure(message: "No worklog is open.") }
        return try WorklogCorrectionPreview.check(
            WorklogCorrectionPreviewRequest(
                originalStart: original.start, originalEnd: original.end,
                start: (closedGaps?.start ?? changedStart.map(formatTimestamp)).map { .init(at: $0) },
                end: (closedGaps?.end ?? changedEnd.map(formatTimestamp)).map { .init(at: $0) },
                timeZone: calendar.timeZone.identifier,
                now: formatTimestamp(now)),
            rules: rules)
    }

    /// Previews the chosen minutes at once, and again when the Rust core has compared them with the task's neighboring
    /// worklogs.
    private func previewDraft() {
        closedGaps = nil
        gapReads.reset()
        previewDuration()
        guard canSubmit, let original else { return }
        gapReads.start({ [weak self] in try await self?.closeGaps(of: original) }) { [weak self] outcome in
            guard let self, case .success(let times?) = outcome else { return }
            showClosedGaps(times)
        }
    }

    private func showClosedGaps(_ times: WorklogGapTimes) {
        closedGaps = times
        previewDuration()
    }

    private func previewDuration() {
        let seconds = original?.end == nil ? nil : (try? preview(at: clock.now))?.durationSeconds
        durationSeconds = seconds.flatMap { $0 > 0 ? $0 : nil }
    }
}
