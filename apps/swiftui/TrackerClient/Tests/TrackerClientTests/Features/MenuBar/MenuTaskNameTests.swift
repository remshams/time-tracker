import XCTest
@testable import TrackerClient

final class MenuTaskNameTests: XCTestCase {
    /// Counts a "W" as three wide, like a wide letter, and everything else as one.
    @MainActor
    private func name(_ text: String, limit: Double) -> MenuTaskName {
        MenuTaskName(text, limit: limit) { $0.reduce(0) { $0 + ($1 == "W" ? 3 : 1) } }
    }

    @MainActor
    func testNameThatFitsStaysAsItIs() async {
        let fitting = name("abcdefgh", limit: 8)
        XCTAssertEqual(fitting.text, "abcdefgh")
        XCTAssertEqual(fitting.toolTip("Logged today"), "Logged today")
        XCTAssertNil(fitting.toolTip(nil))
    }

    @MainActor
    func testLongNameLosesAsMuchOfItsMiddleAsItsWidthNeeds() async {
        XCTAssertEqual(name("abcdefghi", limit: 8).text, "abcd…ghi")
        XCTAssertEqual(name("WWWWWWWWW", limit: 8).text, "W…W")
        XCTAssertEqual(name("abcdefghi", limit: 0).text, "…")
    }

    @MainActor
    func testShortenedNameNeverSplitsAnEmoji() async {
        XCTAssertEqual(name(String(repeating: "👩‍👩‍👧", count: 9), limit: 4).text, "👩‍👩‍👧👩‍👩‍👧…👩‍👩‍👧")
    }

    @MainActor
    func testToolTipOfAShortenedNameStartsWithTheWholeName() async {
        let shortened = name("abcdefghi", limit: 8)
        XCTAssertEqual(shortened.toolTip("Logged today"), "abcdefghi\nLogged today")
        XCTAssertEqual(shortened.toolTip(nil), "abcdefghi")
    }
}
