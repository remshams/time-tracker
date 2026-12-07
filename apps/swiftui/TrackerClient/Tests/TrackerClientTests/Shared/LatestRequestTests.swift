import XCTest
@testable import TrackerClient

/// A reply the test sends when it chooses, so a request can still run while a newer one starts.
@MainActor
private final class PendingReplies {
    private var continuations: [CheckedContinuation<String, any Error>] = []
    private(set) var sent = 0

    func reply() async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            continuations.append(continuation)
            sent += 1
        }
    }

    func answer(_ index: Int, with value: String) { continuations[index].resume(returning: value) }

    func fail(_ index: Int, with error: any Error) { continuations[index].resume(throwing: error) }

    func waitUntilSent(_ count: Int) async {
        while sent < count { await Task.yield() }
    }
}

private func settle() async {
    for _ in 0..<20 { await Task.yield() }
}

final class LatestRequestTests: XCTestCase {
    @MainActor
    func testStartDeliversTheReplyOfTheLatestRequestOnly() async throws {
        let requests = LatestRequest()
        let replies = PendingReplies()
        var delivered: [String] = []
        for _ in 0..<2 {
            requests.start({ try await replies.reply() }) { delivered.append((try? $0.get()) ?? "failure") }
        }
        await replies.waitUntilSent(2)
        replies.answer(1, with: "newer")
        await settle()
        replies.answer(0, with: "older")
        await settle()
        XCTAssertEqual(delivered, ["newer"])
    }

    @MainActor
    func testStartDeliversAFailure() async throws {
        let requests = LatestRequest()
        let replies = PendingReplies()
        var delivered: [String] = []
        requests.start({ try await replies.reply() }) { outcome in
            if case .failure(let error) = outcome { delivered.append(error.localizedDescription) }
        }
        await replies.waitUntilSent(1)
        replies.fail(0, with: BridgeFailure(message: "Offline"))
        await settle()
        XCTAssertEqual(delivered, ["Offline"])
    }

    @MainActor
    func testResetDropsTheRunningReply() async throws {
        let requests = LatestRequest()
        let replies = PendingReplies()
        var delivered: [String] = []
        requests.start({ try await replies.reply() }) { delivered.append((try? $0.get()) ?? "failure") }
        requests.reset()
        await replies.waitUntilSent(1)
        replies.answer(0, with: "dropped")
        await settle()
        XCTAssertEqual(delivered, [])
    }

    @MainActor
    func testRunReturnsNilOnceANewerRequestStarted() async throws {
        let requests = LatestRequest()
        let replies = PendingReplies()
        let older = Task { await requests.run { try await replies.reply() } }
        await replies.waitUntilSent(1)
        let newer = Task { await requests.run { try await replies.reply() } }
        await replies.waitUntilSent(2)
        replies.answer(0, with: "older")
        replies.answer(1, with: "newer")
        let olderOutcome = await older.value
        let newerOutcome = try await newer.value.map { try $0.get() }
        XCTAssertNil(olderOutcome)
        XCTAssertEqual(newerOutcome, "newer")
    }

    @MainActor
    func testRunReturnsNilAfterAReset() async throws {
        let requests = LatestRequest()
        let replies = PendingReplies()
        let running = Task { await requests.run { try await replies.reply() } }
        await replies.waitUntilSent(1)
        requests.reset()
        replies.answer(0, with: "dropped")
        let outcome = await running.value
        XCTAssertNil(outcome)
    }
}
