import XCTest
@testable import TrackerClient

@MainActor
final class ToastsTests: XCTestCase {
    func testANewToastReplacesTheCurrentOneWithANewID() async {
        var toasts = Toasts()
        XCTAssertNil(toasts.current)
        toasts.show("Copied")
        let first = try? XCTUnwrap(toasts.current)
        toasts.show("Copied")
        XCTAssertEqual(toasts.current?.text, "Copied")
        XCTAssertNotEqual(toasts.current?.id, first?.id, "The same text shows again.")
    }

    func testDismissingAnOlderToastKeepsTheNewerOne() async throws {
        var toasts = Toasts()
        toasts.show("First")
        let first = try XCTUnwrap(toasts.current)
        toasts.show("Second")
        let second = try XCTUnwrap(toasts.current)
        toasts.dismiss(first)
        XCTAssertEqual(toasts.current, second)
        toasts.dismiss(second)
        XCTAssertNil(toasts.current)
        toasts.show("Third")
        toasts.clear()
        XCTAssertNil(toasts.current)
    }
}
