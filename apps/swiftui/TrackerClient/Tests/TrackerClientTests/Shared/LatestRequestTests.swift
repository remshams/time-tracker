import Foundation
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

    func waitUntilSent(_ count: Int, file: StaticString = #filePath, line: UInt = #line) async throws {
        let deadline = Date().addingTimeInterval(0.5)
        while sent < count {
            guard Date() < deadline else {
                throw TestTimeout(description: "Timed out waiting for \(count) requests at \(file):\(line)")
            }
            await Task.yield()
        }
    }
}

/// Waits for a reply that the test expects. For a reply that must not arrive, wait for one that was sent after it.
@MainActor
private func waitUntil(
    _ condition: @MainActor () -> Bool, file: StaticString = #filePath, line: UInt = #line
) async throws {
    let deadline = Date().addingTimeInterval(5)
    while !condition() {
        guard Date() < deadline else { throw TestTimeout(description: "Timed out at \(file):\(line)") }
        await Task.yield()
    }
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
        try await replies.waitUntilSent(2)
        replies.answer(1, with: "newer")
        try await waitUntil { !delivered.isEmpty }
        replies.answer(0, with: "older")
        requests.start({ try await replies.reply() }) { delivered.append((try? $0.get()) ?? "failure") }
        try await replies.waitUntilSent(3)
        replies.answer(2, with: "last")
        try await waitUntil { delivered.contains("last") }
        XCTAssertEqual(delivered, ["newer", "last"])
    }

    @MainActor
    func testStartDeliversAFailure() async throws {
        let requests = LatestRequest()
        let replies = PendingReplies()
        var delivered: [String] = []
        requests.start({ try await replies.reply() }) { outcome in
            if case .failure(let error) = outcome { delivered.append(error.localizedDescription) }
        }
        try await replies.waitUntilSent(1)
        replies.fail(0, with: BridgeFailure(message: "Offline"))
        try await waitUntil { !delivered.isEmpty }
        XCTAssertEqual(delivered, ["Offline"])
    }

    @MainActor
    func testResetDropsTheRunningReply() async throws {
        let requests = LatestRequest()
        let replies = PendingReplies()
        var delivered: [String] = []
        requests.start({ try await replies.reply() }) { delivered.append((try? $0.get()) ?? "failure") }
        requests.reset()
        try await replies.waitUntilSent(1)
        replies.answer(0, with: "dropped")
        // From another `LatestRequest`, because a later `start` on this one would drop the reply too.
        let others = LatestRequest()
        others.start({ try await replies.reply() }) { delivered.append((try? $0.get()) ?? "failure") }
        try await replies.waitUntilSent(2)
        replies.answer(1, with: "next")
        try await waitUntil { delivered.contains("next") }
        XCTAssertEqual(delivered, ["next"])
    }

    @MainActor
    func testRunKeepsTheReplyOfAnEarlierRunThatALaterRunOverlaps() async throws {
        let requests = LatestRequest()
        let replies = PendingReplies()
        let earlier = Task { await requests.run { try await replies.reply() } }
        try await replies.waitUntilSent(1)
        let later = Task { await requests.run { try await replies.reply() } }
        try await replies.waitUntilSent(2)
        replies.answer(0, with: "earlier")
        replies.answer(1, with: "later")
        let earlierOutcome = try await earlier.value.map { try $0.get() }
        let laterOutcome = try await later.value.map { try $0.get() }
        XCTAssertEqual(earlierOutcome, "earlier")
        XCTAssertEqual(laterOutcome, "later")
    }

    @MainActor
    func testStartDoesNotSupersedeARun() async throws {
        let requests = LatestRequest()
        let replies = PendingReplies()
        let running = Task { await requests.run { try await replies.reply() } }
        try await replies.waitUntilSent(1)
        requests.start({ try await replies.reply() }) { _ in }
        try await replies.waitUntilSent(2)
        replies.answer(0, with: "kept")
        replies.answer(1, with: "started")
        let outcome = try await running.value.map { try $0.get() }
        XCTAssertEqual(outcome, "kept")
    }

    @MainActor
    func testRunReturnsNilAfterAReset() async throws {
        let requests = LatestRequest()
        let replies = PendingReplies()
        let running = Task { await requests.run { try await replies.reply() } }
        try await replies.waitUntilSent(1)
        requests.reset()
        replies.answer(0, with: "dropped")
        let outcome = await running.value
        XCTAssertNil(outcome)
    }
}
