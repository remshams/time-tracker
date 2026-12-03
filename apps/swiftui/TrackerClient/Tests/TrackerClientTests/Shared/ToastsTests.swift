import XCTest
@testable import TrackerClient

@MainActor
final class ToastsTests: XCTestCase {
    func testANewToastReplacesTheCurrentOneWithANewID() async {
        var toasts = Toasts()
        XCTAssertNil(toasts.current)
        toasts = toasts.showing("Copied")
        let first = try? XCTUnwrap(toasts.current)
        toasts = toasts.showing("Copied")
        XCTAssertEqual(toasts.current?.text, "Copied")
        XCTAssertNotEqual(toasts.current?.id, first?.id, "The same text shows again.")
    }

    func testDismissingAnOlderToastKeepsTheNewerOne() async throws {
        var toasts = Toasts().showing("First")
        let first = try XCTUnwrap(toasts.current)
        toasts = toasts.showing("Second")
        let second = try XCTUnwrap(toasts.current)
        XCTAssertEqual(toasts.dismissing(first), toasts, "Dismissing an older toast changes nothing.")
        toasts = toasts.dismissing(second)
        XCTAssertNil(toasts.current)
        XCTAssertNil(toasts.showing("Third").cleared().current)
    }
}
