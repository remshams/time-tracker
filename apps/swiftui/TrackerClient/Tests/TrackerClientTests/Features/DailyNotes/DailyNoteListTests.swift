import Foundation
import XCTest
@testable import TrackerClient

@MainActor
final class DailyNoteListTests: XCTestCase {
    func testSplitsANoteIntoLinesAndItems() async {
        XCTAssertEqual(
            DailyNoteList.lines("Review\n- Fixed tests\n\n-no space\n- "),
            [
                .init(isItem: false, text: "Review"), .init(isItem: true, text: "Fixed tests"),
                .init(isItem: false, text: ""), .init(isItem: false, text: "-no space"), .init(isItem: true, text: ""),
            ])
        XCTAssertEqual(DailyNoteList.lines(""), [.init(isItem: false, text: "")])
    }

    func testCarriageReturnsBreakLinesLikeNewlines() async {
        XCTAssertEqual(
            DailyNoteList.lines("- a\r\n- b\rc"),
            [.init(isItem: true, text: "a"), .init(isItem: true, text: "b"), .init(isItem: false, text: "c")])
        XCTAssertEqual(
            DailyNoteList.itemRanges("- a\r\n- b\rc"),
            [NSRange(location: 0, length: 3), NSRange(location: 5, length: 3)])
    }

    func testNormalizesLineBreaksToNewlines() async {
        XCTAssertEqual(DailyNoteList.normalizingLineBreaks("a\r\nb\rc\n\r\nd"), "a\nb\nc\n\nd")
        XCTAssertEqual(DailyNoteList.normalizingLineBreaks("a\nb"), "a\nb")
    }

    func testFindsTheRangesOfListItemsInUTF16() async {
        XCTAssertEqual(
            DailyNoteList.itemRanges("- 🚀 a\nText\n- b\n"),
            [NSRange(location: 0, length: 6), NSRange(location: 12, length: 3)])
        XCTAssertEqual(DailyNoteList.itemRanges("- "), [NSRange(location: 0, length: 2)])
        XCTAssertEqual(DailyNoteList.itemRanges("Text\n-b"), [])
        XCTAssertEqual(DailyNoteList.itemRanges(""), [])
    }

    func testReturnAtTheEndOfAnItemStartsTheNextItem() async {
        XCTAssertEqual(
            DailyNoteList.returnEdit("- Fixed tests", selection: NSRange(location: 13, length: 0)),
            .init(range: NSRange(location: 13, length: 0), replacement: "\n- "))
        XCTAssertEqual(
            DailyNoteList.returnEdit("Intro\n- a\nOutro", selection: NSRange(location: 9, length: 0)),
            .init(range: NSRange(location: 9, length: 0), replacement: "\n- "))
    }

    func testReturnOnAnItemWithOnlyTheMarkerEndsTheList() async {
        XCTAssertEqual(
            DailyNoteList.returnEdit("- a\n- ", selection: NSRange(location: 6, length: 0)),
            .init(range: NSRange(location: 4, length: 2), replacement: ""))
        XCTAssertEqual(
            DailyNoteList.returnEdit("- \nNext", selection: NSRange(location: 2, length: 0)),
            .init(range: NSRange(location: 0, length: 2), replacement: ""))
    }

    func testReturnElsewhereOnlyBreaksTheLine() async {
        let cases: [(String, NSRange)] = [
            ("Plain text", NSRange(location: 10, length: 0)),
            ("- Fixed tests", NSRange(location: 5, length: 0)),
            ("- Fixed tests", NSRange(location: 13, length: 1)),
            ("- Fixed tests", NSRange(location: 14, length: 0)),
            ("-", NSRange(location: 1, length: 0)),
            ("- a\nb", NSRange(location: 5, length: 0)),
            ("", NSRange(location: 0, length: 0)),
        ]
        for (text, selection) in cases {
            XCTAssertNil(DailyNoteList.returnEdit(text, selection: selection), "\(text) at \(selection)")
        }
    }
}
