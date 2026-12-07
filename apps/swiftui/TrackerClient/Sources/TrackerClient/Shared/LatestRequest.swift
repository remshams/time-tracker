/// Drops the reply to a read once a newer read or a reset superseded it.
///
/// A store keeps one per kind of read whose reply can arrive after the user moved on: a search for an older query, a
/// page of a task that is no longer selected, a preview for other days or a report for another connection. Each read
/// goes through `start` or `run`, and the request closure captures what it asks for, such as the task, the day or the
/// query. Starting the next read supersedes the running one, whatever it asks for, and `reset` supersedes it without
/// starting another, for example when a dialog closes or the connection changes. Requests are never cancelled; only
/// their replies are dropped. See ADR 0050.
final class LatestRequest {
    private var latest = 0

    /// Sends `request` and passes its outcome to `deliver`, unless a later `start`, `run` or `reset` superseded it
    /// while it ran.
    func start<Reply>(
        _ request: @escaping () async throws -> Reply,
        deliver: @escaping (Result<Reply, any Error>) -> Void
    ) {
        let ticket = begin()
        Task { [weak self] in
            let outcome = await Self.outcome(of: request)
            guard let self, ticket == latest else { return }
            deliver(outcome)
        }
    }

    /// Sends `request` and returns its outcome, or `nil` when a later `start`, `run` or `reset` superseded it while it
    /// ran. Callers that wait for the read, such as `TrackerSync`'s refresh, use this instead of `start`.
    func run<Reply>(_ request: () async throws -> Reply) async -> Result<Reply, any Error>? {
        let ticket = begin()
        let outcome = await Self.outcome(of: request)
        return ticket == latest ? outcome : nil
    }

    /// Drops the reply of the running request.
    func reset() {
        latest += 1
    }

    private func begin() -> Int {
        latest += 1
        return latest
    }

    private static func outcome<Reply>(of request: () async throws -> Reply) async -> Result<Reply, any Error> {
        do {
            return .success(try await request())
        } catch {
            return .failure(error)
        }
    }
}
