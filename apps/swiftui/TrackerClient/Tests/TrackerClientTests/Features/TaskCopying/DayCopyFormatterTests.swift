import XCTest
@testable import TrackerClient

/// The day copy format the desktop clients share. The cases come from the "Copy cases" section of ADR 0047
/// (docs/architecture/adr/0047-keep-a-daily-note-per-task-and-local-date.md); tt-desktop's copy tests keep the same
/// cases, so change them there and in both clients together.
@MainActor
final class DayCopyFormatterTests: XCTestCase {
    func testRoundsTheTimeTodayLikeTheADRTable() async {
        let cases: [(TimeInterval, String)] = [
            (0, "0m"), (7 * 60 + 29, "0m"), (7 * 60 + 30, "15m"), (45 * 60, "45m"),
            (3_600 + 22 * 60 + 30, "1h 30m"), (2 * 3_600, "2h 0m"), (3 * 3_600 + 14 * 60 + 42, "3h 15m"),
        ]
        for (seconds, text) in cases {
            XCTAssertEqual(DayCopyFormatter.duration(seconds), text, "\(seconds) seconds")
        }
        XCTAssertEqual(DayCopyFormatter.duration(.infinity), "0m", "A time it can't round copies as no time.")
    }

    func testJoinsNoteLinesWithSemicolons() async {
        let row = DayCopyRow(name: "Review", duration: "1h 30m", note: "Fixed tests\nWrote docs")
        XCTAssertEqual(row.text, "Review\t1h 30m\tFixed tests; Wrote docs")
    }

    func testTurnsTabsInNamesAndNotesIntoSpaces() async {
        let row = DayCopyRow(name: "A\tB", duration: "1h 30m", note: "x\ty")
        XCTAssertEqual(row.text, "A B\t1h 30m\tx y")
    }

    func testLeavesTheNoteCellOfATaskWithoutANoteEmpty() async {
        let row = DayCopyRow(name: "Review", duration: "1h 30m", note: nil)
        XCTAssertEqual(row.text, "Review\t1h 30m\t")
    }

    func testTurnsAnEmptyNoteLineIntoTwoSeparators() async {
        let row = DayCopyRow(name: "Review", duration: "1h 30m", note: "Fixed tests\n\nWrote docs")
        XCTAssertEqual(row.text, "Review\t1h 30m\tFixed tests; ; Wrote docs")
    }

    func testJoinsRowsWithLineBreaksAndNoTrailingOne() async {
        let rows = [
            DayCopyRow(name: "Review", duration: "1h 30m", note: "Fixed tests\nWrote docs"),
            DayCopyRow(name: "Review", duration: "1h 30m", note: nil),
        ]
        XCTAssertEqual(DayCopyFormatter.day(rows), "Review\t1h 30m\tFixed tests; Wrote docs\nReview\t1h 30m\t")
        XCTAssertEqual(DayCopyFormatter.day([]), "")
    }

    func testPreviewTextPutsArrowsBetweenTheCells() async {
        XCTAssertEqual(
            DayCopyRow(name: "A\tB", duration: "45m", note: "x\ny").previewText, "A B \u{21E5} 45m \u{21E5} x; y")
        XCTAssertEqual(
            DayCopyRow(name: "Review", duration: "45m", note: nil).previewText, "Review \u{21E5} 45m",
            "Without a note the preview ends after the duration.")
    }
}
