import Foundation
import Observation

/// Holds the worklog correction dialog and sends its request.
///
/// The sheet and the worklog menus read this store from the SwiftUI environment. Closing leaves the content in
/// place, because SwiftUI renders the sheet during its dismissal animation. `open` replaces it.
@Observable
public final class WorklogCorrectionStore {
    public private(set) var isPresented = false {
        didSet { gate.update(self, isShown: isPresented) }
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
    private var calendar = Calendar(identifier: .gregorian)

    private let client: any TrackerClient
    private let rules: any WorklogRules
    private let clock: any TrackerClock
    private let connection: ConnectionStore
    private let catalog: TaskCatalogStore
    private let history: WorklogHistoryStore
    private let tracking: TrackingStore
    private let gate: PresentationGate
    private let reloadAfterWrite: @MainActor () async -> Void

    init(
        client: any TrackerClient, rules: any WorklogRules, clock: any TrackerClock, connection: ConnectionStore,
        catalog: TaskCatalogStore,
        history: WorklogHistoryStore, tracking: TrackingStore, gate: PresentationGate,
        reloadAfterWrite: @escaping @MainActor () async -> Void
    ) {
        self.client = client
        self.rules = rules
        self.clock = clock
        self.connection = connection
        self.catalog = catalog
        self.history = history
        self.tracking = tracking
        self.gate = gate
        self.reloadAfterWrite = reloadAfterWrite
    }

    public var canOpen: Bool { connection.confirmed && !gate.isClaimed }

    public var canEdit: Bool { isPresented && !isSubmitting }

    public var canSubmit: Bool { canEdit && (changedStart != nil || changedEnd != nil) }

    /// The draft start: the original start while it stays in its minute, otherwise the chosen minute.
    public var start: Date { changedStart ?? parseTimestamp(original?.start) ?? draftStart }

    /// The draft end, or `nil` while the worklog runs.
    public var end: Date? { changedEnd ?? parseTimestamp(original?.end) }

    public var timezone: TimeZone { calendar.timeZone }

    /// Opens a worklog from the shown history, or the running one.
    public func open(worklogID: String, timezone: TimeZone = .current) {
        guard let worklog = history.worklog(withID: worklogID, tracking: tracking) else { return }
        open(worklog: worklog, timezone: timezone)
    }

    /// Opens `worklog` with the times the correction expects, such as a worklog the day overview shows.
    public func open(worklog: WorklogItem, timezone: TimeZone = .current) {
        guard canOpen, let start = parseTimestamp(worklog.start),
            worklog.end == nil || parseTimestamp(worklog.end) != nil
        else { return }
        original = worklog
        taskName = catalog.tasks.first { $0.id == worklog.taskId }?.name ?? "Unknown task"
        draftStart = start
        draftEnd = parseTimestamp(worklog.end)
        calendar.timeZone = timezone
        error = nil
        isPresented = true
        previewDuration()
    }

    public func setStart(_ value: Date) {
        guard canEdit else { return }
        draftStart = minute(value)
        error = nil
        previewDuration()
    }

    public func setEnd(_ value: Date) {
        guard canEdit, original?.end != nil else { return }
        draftEnd = minute(value)
        error = nil
        previewDuration()
    }

    public func cancel() {
        guard !isSubmitting else { return }
        isPresented = false
    }

    public func submit() {
        guard canSubmit, let original else { return }
        let now = clock.now
        let preview: WorklogCorrectionPreview
        do {
            preview = try self.preview(at: now)
        } catch {
            self.error = error.localizedDescription
            return
        }
        guard preview.problem == nil, let replacementStart = preview.start else {
            error = preview.message ?? "The times can't be read."
            return
        }
        let replacementEnd = preview.end
        isSubmitting = true
        error = nil
        Task { [weak self] in
            guard let self else { return }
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
                start: changedStart.map { .init(at: formatTimestamp($0)) },
                end: changedEnd.map { .init(at: formatTimestamp($0)) }, timeZone: calendar.timeZone.identifier,
                now: formatTimestamp(now)),
            rules: rules)
    }

    private func previewDuration() {
        let seconds = original?.end == nil ? nil : (try? preview(at: clock.now))?.durationSeconds
        durationSeconds = seconds.flatMap { $0 > 0 ? $0 : nil }
    }
}
