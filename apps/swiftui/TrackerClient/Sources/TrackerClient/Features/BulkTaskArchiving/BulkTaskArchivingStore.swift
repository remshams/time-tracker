import Foundation
import Observation

/// Holds the bulk archive dialog, loads its preview and sends its request.
///
/// The sheet and the sidebar toolbar read this store from the SwiftUI environment. Closing leaves the content in
/// place, because SwiftUI renders the sheet during its dismissal animation. `open` replaces it.
@Observable
public final class BulkTaskArchivingStore {
    public private(set) var isPresented = false {
        didSet { gate.update(self, isShown: isPresented) }
    }
    public private(set) var daysText = "14"
    public private(set) var isLoading = false
    public private(set) var isSubmitting = false
    public private(set) var error: String?
    public private(set) var archivedCount: Int?
    private var preview: InactiveTaskPreview?
    private let previews = LatestRequest()

    private let client: any TrackerClient
    private let clock: any TrackerClock
    private let connection: ConnectionStore
    private let gate: PresentationGate
    private let recordPreviewFailure: @MainActor (Error) -> Void
    private let reloadAfterWrite: @MainActor (_ then: () -> Void) async -> Void

    init(
        client: any TrackerClient, clock: any TrackerClock, connection: ConnectionStore,
        gate: PresentationGate, recordPreviewFailure: @escaping @MainActor (Error) -> Void,
        reloadAfterWrite: @escaping @MainActor (_ then: () -> Void) async -> Void
    ) {
        self.client = client
        self.clock = clock
        self.connection = connection
        self.gate = gate
        self.recordPreviewFailure = recordPreviewFailure
        self.reloadAfterWrite = reloadAfterWrite
    }

    public var canOpen: Bool { connection.confirmed && !gate.isClaimed }
    public var hasPreview: Bool { preview != nil }
    public var tasks: [TaskItem] { preview?.tasks ?? [] }

    /// A kept preview always matches `days`, and a finished archive has no preview, because `refresh` and `submit`
    /// clear it.
    public var canSubmit: Bool { isPresented && !isLoading && !isSubmitting && !tasks.isEmpty }

    private var days: Int? {
        guard daysText.allSatisfy({ $0.isASCII && $0.isNumber }), let value = UInt32(daysText), value > 0
        else { return nil }
        return Int(value)
    }

    public func open() {
        guard canOpen else { return }
        daysText = "14"
        preview = nil
        isPresented = true
        refresh()
    }

    public func setDays(_ text: String) {
        guard isPresented, !isSubmitting, text != daysText else { return }
        daysText = text
        refresh()
    }

    /// Loads the preview for the entered days. The reply of an earlier preview is dropped.
    public func refresh() {
        guard isPresented, !isSubmitting else { return }
        if preview?.inactiveDays != days { preview = nil }
        archivedCount = nil
        error = days == nil ? "Enter a positive whole number of days." : nil
        isLoading = days != nil
        guard let days else { return previews.reset() }
        load(days: days)
    }

    public func cancel() {
        guard !isSubmitting else { return }
        previews.reset()
        isLoading = false
        isPresented = false
    }

    public func submit() {
        guard canSubmit, let preview else { return }
        isSubmitting = true
        Task { [weak self] in
            guard let self else { return }
            do {
                archivedCount = try await client.archiveInactiveTasks(preview: preview).archivedCount
            } catch {
                self.error = "\(writeFailure(error).localizedDescription) Refresh the preview before trying again."
            }
            self.preview = nil
            isSubmitting = false
            await reloadAfterWrite({})
        }
    }

    private func load(days: Int) {
        let asOf = formatTimestamp(clock.now)
        previews.start({ [client] in try await client.previewInactiveTasks(inactiveDays: days, asOf: asOf) }) {
            [weak self] outcome in self?.finishPreview(outcome, days: days, asOf: asOf)
        }
    }

    private func finishPreview(_ outcome: Result<InactiveTaskPreview, any Error>, days: Int, asOf: String) {
        isLoading = false
        do {
            let value = try outcome.get()
            guard value.inactiveDays == days, parseTimestamp(value.asOf) == parseTimestamp(asOf),
                Set(value.tasks.map(\.id)).count == value.tasks.count,
                value.tasks.allSatisfy({ !$0.archived })
            else {
                throw BridgeFailure(
                    message: "The tracker returned an invalid archive preview.", kind: "protocol",
                    requiresRefresh: true)
            }
            preview = value
        } catch {
            preview = nil
            self.error = error.localizedDescription
            recordPreviewFailure(error)
        }
    }
}
