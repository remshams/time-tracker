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

    func testQuotesANoteWithALineBreakAndKeepsTheBreak() async {
        let row = DayCopyRow(name: "Review", duration: "1h 30m", note: "Fixed tests\nWrote docs")
        XCTAssertEqual(row.text(.taskTimeAndNote), "Review\t1h 30m\t\"Fixed tests\nWrote docs\"")
    }

    func testTurnsTabsInNamesAndNotesIntoSpaces() async {
        let row = DayCopyRow(name: "A\tB", duration: "1h 30m", note: "x\ty")
        XCTAssertEqual(row.text(.taskTimeAndNote), "A B\t1h 30m\tx y")
    }

    func testLeavesTheNoteCellOfATaskWithoutANoteEmpty() async {
        let row = DayCopyRow(name: "Review", duration: "1h 30m", note: nil)
        XCTAssertEqual(row.text(.taskTimeAndNote), "Review\t1h 30m\t")
    }

    func testQuotesANoteWithADoubleQuoteAndDoublesTheQuote() async {
        let row = DayCopyRow(name: "Review", duration: "1h 30m", note: "Said \"hi\"")
        XCTAssertEqual(row.text(.taskTimeAndNote), "Review\t1h 30m\t\"Said \"\"hi\"\"\"")
    }

    func testKeepsAnEmptyNoteLineInsideTheQuotes() async {
        let row = DayCopyRow(name: "Review", duration: "1h 30m", note: "Fixed tests\n\nWrote docs")
        XCTAssertEqual(row.text(.taskTimeAndNote), "Review\t1h 30m\t\"Fixed tests\n\nWrote docs\"")
    }

    func testTurnsTabsIntoSpacesInsideAQuotedNote() async {
        let row = DayCopyRow(name: "Review", duration: "1h 30m", note: "- a\tb\n- c")
        XCTAssertEqual(row.text(.note), "\"- a b\n- c\"")
    }

    func testJoinsRowsWithLineBreaksAndNoTrailingOne() async {
        let rows = [
            DayCopyRow(name: "Review", duration: "1h 30m", note: "Fixed tests\nWrote docs"),
            DayCopyRow(name: "Review", duration: "1h 30m", note: nil),
        ]
        XCTAssertEqual(DayCopyFormatter.day(rows), "Review\t1h 30m\t\"Fixed tests\nWrote docs\"\nReview\t1h 30m\t")
        XCTAssertEqual(DayCopyFormatter.day([]), "")
    }

    func testQuotesANoteWithACarriageReturnOrAQuoteBeforeACombiningMark() async {
        let crlf = DayCopyRow(name: "Review", duration: "1h 30m", note: "a\r\nb")
        XCTAssertEqual(crlf.text(.note), "\"a\r\nb\"", "A CRLF is one Character, but it has to be quoted.")
        let carriageReturn = DayCopyRow(name: "Review", duration: "1h 30m", note: "a\rb")
        XCTAssertEqual(carriageReturn.text(.note), "\"a\rb\"")
        let combined = DayCopyRow(name: "Review", duration: "1h 30m", note: "a\"\u{301}b")
        XCTAssertEqual(combined.text(.note), "\"a\"\"\u{301}b\"", "A quote with a combining mark is still a quote.")
    }

    func testCopiesALineOrParagraphSeparatorAsALineBreak() async {
        let row = DayCopyRow(name: "Review", duration: "1h 30m", note: "a\u{2028}b\u{2029}c")
        XCTAssertEqual(row.text(.taskTimeAndNote), "Review\t1h 30m\t\"a\nb\nc\"")
    }

    func testChecksWhichFormatsNeedANote() async {
        XCTAssertEqual(RowCopyFormat.allCases.map { $0.canCopy(note: nil) }, [true, true, false])
        XCTAssertEqual(RowCopyFormat.allCases.map { $0.canCopy(note: "x") }, [true, true, true])
    }

    func testCopiesTheTimeAndNoteTheRowOrTheNoteAlone() async {
        let row = DayCopyRow(name: "A\tB", duration: "45m", note: "x\ny")
        XCTAssertEqual(row.text(.timeAndNote), "45m\t\"x\ny\"")
        XCTAssertEqual(row.text(.taskTimeAndNote), "A B\t45m\t\"x\ny\"")
        XCTAssertEqual(row.text(.note), "\"x\ny\"")
        let without = DayCopyRow(name: "Review", duration: "45m", note: nil)
        XCTAssertEqual(without.text(.timeAndNote), "45m\t", "A missing note copies as an empty cell.")
        XCTAssertEqual(without.text(.note), "")
    }

    func testNamesEachFormatInItsMenuItemAndToast() async {
        XCTAssertEqual(
            RowCopyFormat.allCases, [.timeAndNote, .taskTimeAndNote, .note], "The default comes first in the menu.")
        XCTAssertEqual(RowCopyFormat.allCases.map(\.title), ["Copy Time and Note", "Copy Row", "Copy Note"])
        XCTAssertEqual(
            RowCopyFormat.allCases.map { $0.toast(taskName: "Review") },
            ["Copied the time and note of Review.", "Copied the row of Review.", "Copied the note of Review."])
    }

    func testPreviewsTheCellsWithArrowsAndTheNoteWithItsLineBreaks() async {
        let row = DayCopyRow(name: "A\tB", duration: "45m", note: "Said \"x\"\ny")
        XCTAssertEqual(row.previewCells, ["A B", "45m", "Said \"x\"\ny"], "The preview shows the note without quotes.")
        XCTAssertEqual(row.previewText, "45m \u{21E5} Said \"x\"\ny", "The preview shows what the default copy pastes.")
        let without = DayCopyRow(name: "Review", duration: "45m", note: nil)
        XCTAssertEqual(without.previewCells, ["Review", "45m", ""])
        XCTAssertEqual(without.previewText, "45m", "Without a note the preview ends after the time.")
    }
}
