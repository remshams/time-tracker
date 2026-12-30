/// Drops the reply to a read once a newer read or a reset superseded it.
///
/// The sender keeps one per kind of read whose reply can arrive after the user moved on: a search for an older query, a
/// page of a task that is no longer selected, a preview for other days or a report for another connection. The request
/// closure captures what it asks for, such as the task, the day or the query, so the store compares no keys when the
/// reply arrives. The worklog history is the one exception: it reacts to a newly shown task a turn later, so it also
/// drops a reply that arrives in between. `reset` supersedes the running read without starting another, for
/// example when a dialog closes or the connection changes. Requests are never cancelled; only their replies are
/// dropped, because the bridge can't cancel one.
final class LatestRequest {
    /// Counts the reads that `start` sent and the resets. A `start` reply is current while it is unchanged.
    private var latest = 0
    /// Counts the resets. A `run` reply is current while it is unchanged.
    private var resets = 0

    /// Sends `request` and passes its outcome to `deliver`, unless a later `start` or `reset` superseded it while it
    /// ran.
    func start<Reply>(
        _ request: @escaping () async throws -> Reply,
        deliver: @escaping (Result<Reply, any Error>) -> Void
    ) {
        latest += 1
        let ticket = latest
        Task { [weak self] in
            let outcome = await Self.outcome(of: request)
            guard let self, ticket == latest else { return }
            deliver(outcome)
        }
    }

    /// Sends `request` and returns its outcome, or `nil` when a `reset` superseded it while it ran.
    ///
    /// A later `run` doesn't supersede an earlier one, because each caller waits for its own reply and acts on it.
    /// `TrackerSync` reloads after a write and then, for example, selects the created task, which must be in the
    /// reloaded list even when a poll started another reload meanwhile.
    func run<Reply>(_ request: () async throws -> Reply) async -> Result<Reply, any Error>? {
        let ticket = resets
        let outcome = await Self.outcome(of: request)
        return ticket == resets ? outcome : nil
    }

    /// Drops the reply of every running request.
    func reset() {
        latest += 1
        resets += 1
    }

    private static func outcome<Reply>(of request: () async throws -> Reply) async -> Result<Reply, any Error> {
        do {
            return .success(try await request())
        } catch {
            return .failure(error)
        }
    }
}
