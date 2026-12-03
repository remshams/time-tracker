import XCTest
@testable import TrackerClient

/// The day copy format the desktop clients share (ADR 0047). tt-desktop tests the same cases.
@MainActor
final class DayCopyFormatterTests: XCTestCase {
    func testRoundsEachDurationToTheNearestQuarterHour() async {
        let cases: [(TimeInterval, String)] = [
            (0, "0m"), (7 * 60 + 29, "0m"), (7 * 60 + 30, "15m"), (3_600 + 22 * 60 + 30, "1h 30m"),
            (3 * 3_600 + 14 * 60 + 42, "3h 15m"), (45 * 60, "45m"), (2 * 3_600, "2h 0m"),
        ]
        for (seconds, text) in cases {
            XCTAssertEqual(DayCopyFormatter.duration(seconds), text, "\(seconds) seconds")
        }
        XCTAssertEqual(DayCopyFormatter.duration(nil), "0m", "An unknown time copies as no time.")
    }

    func testWritesTabSeparatedRowsJoinedByLineBreaksWithoutATrailingOne() async {
        let rows = [
            DayCopyRow(name: "Billing API migration", duration: "3h 15m", note: "Moved endpoints\nFixed rounding"),
            DayCopyRow(name: "Code review", duration: "1h 30m", note: nil),
            DayCopyRow(name: "Sprint planning", duration: "45m", note: "Estimated epics"),
        ]
        XCTAssertEqual(
            DayCopyFormatter.day(rows),
            "Billing API migration\t3h 15m\tMoved endpoints; Fixed rounding\n"
                + "Code review\t1h 30m\t\n"
                + "Sprint planning\t45m\tEstimated epics")
        XCTAssertEqual(DayCopyFormatter.day([]), "")
    }

    func testTabsInNamesAndNotesBecomeSingleSpaces() async {
        let row = DayCopyRow(name: "Ops\tcall", duration: "15m", note: "a\tb\n\tc")
        XCTAssertEqual(row.cells, ["Ops call", "15m", "a b;  c"])
        XCTAssertEqual(DayCopyFormatter.row(row), "Ops call\t15m\ta b;  c")
    }

    func testAMissingNoteLeavesItsCellEmpty() async {
        XCTAssertEqual(DayCopyRow(name: "Code review", duration: "45m", note: nil).cells, ["Code review", "45m", ""])
    }
}
