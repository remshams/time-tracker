import XCTest
@testable import TrackerClient

@MainActor
final class DailyNoteTextTests: XCTestCase {
    func testNormalizesLineEndingsAndTrimsLikeTheCore() async {
        XCTAssertEqual(DailyNoteText.normalized("  one\r\ntwo\rthree\n\n "), "one\ntwo\nthree")
        XCTAssertEqual(DailyNoteText.normalized(" \n\t "), "")
        XCTAssertEqual(DailyNoteText.normalized("keeps\ttabs\ninside"), "keeps\ttabs\ninside")
    }

    func testCountsUnicodeScalarsOfTheNormalizedText() async {
        XCTAssertEqual(DailyNoteText.length("  abc  "), 3)
        XCTAssertEqual(DailyNoteText.length("e\u{301}"), 2, "A combining accent counts as its own scalar.")
        XCTAssertEqual(DailyNoteText.length("👍"), 1)
        XCTAssertEqual(DailyNoteText.length("a\r\nb"), 3)
    }

    func testShowsTheCounterFromNineteenHundredScalars() async {
        XCTAssertNil(DailyNoteText.counterText(String(repeating: "x", count: 1_899)))
        XCTAssertEqual(DailyNoteText.counterText(String(repeating: "x", count: 1_900)), "1,900 / 2,000")
        XCTAssertEqual(DailyNoteText.counterText(String(repeating: "x", count: 1_986)), "1,986 / 2,000")
        XCTAssertEqual(DailyNoteText.counterText(String(repeating: "x", count: 12_345)), "12,345 / 2,000")
        XCTAssertNil(DailyNoteText.counterText(String(repeating: "x", count: 1_899) + "   "), "Trimmed space is free.")
    }

    func testRejectsMoreThanTwoThousandScalars() async {
        XCTAssertFalse(DailyNoteText.isTooLong(String(repeating: "x", count: 2_000)))
        XCTAssertTrue(DailyNoteText.isTooLong(String(repeating: "x", count: 2_001)))
    }

    func testSummaryTextsCountMissingNotes() async {
        let day = "Wednesday, 2 December"
        XCTAssertEqual(
            DailyNotesSummary(total: 3, written: 2, durationText: "5h 30m", notesLoaded: true).subtitle(date: day),
            "Wednesday, 2 December · 5h 30m · 1 note missing")
        XCTAssertEqual(
            DailyNotesSummary(total: 3, written: 1, durationText: "5h 30m", notesLoaded: true).subtitle(date: day),
            "Wednesday, 2 December · 5h 30m · 2 notes missing")
        XCTAssertEqual(
            DailyNotesSummary(total: 2, written: 2, durationText: "1h 0m", notesLoaded: true).subtitle(date: day),
            "Wednesday, 2 December · 1h 0m · All notes written")
        XCTAssertEqual(
            DailyNotesSummary(total: 2, written: 0, durationText: nil, notesLoaded: false).subtitle(date: day),
            "Wednesday, 2 December", "Before the notes load, nothing counts as missing.")
        XCTAssertEqual(
            DailyNotesSummary(total: 0, written: 0, durationText: "0m", notesLoaded: true).subtitle(date: day),
            "Wednesday, 2 December · nothing tracked yet")
    }

    func testProgressShowsOnceNotesLoadedOnADayWithTime() async {
        XCTAssertFalse(DailyNotesSummary(total: 0, written: 0, durationText: nil, notesLoaded: true).showsProgress)
        XCTAssertFalse(DailyNotesSummary(total: 2, written: 0, durationText: nil, notesLoaded: false).showsProgress)
        let partial = DailyNotesSummary(total: 2, written: 1, durationText: nil, notesLoaded: true)
        XCTAssertTrue(partial.showsProgress)
        XCTAssertFalse(partial.isComplete)
        XCTAssertEqual(partial.missing, 1)
        XCTAssertTrue(DailyNotesSummary(total: 2, written: 2, durationText: nil, notesLoaded: true).isComplete)
        XCTAssertFalse(DailyNotesSummary(total: 2, written: 2, durationText: nil, notesLoaded: false).isComplete)
    }

    func testCopyPreviewNamesTheRowsWithoutANote() async {
        let preview = DailyNotesCopyPreview(rows: [
            DayCopyRow(name: "Billing", duration: "1h 0m", note: "Done"),
            DayCopyRow(name: "Code review", duration: "45m", note: nil),
        ])
        XCTAssertEqual(preview.heading, "Copies 2 rows")
        XCTAssertEqual(preview.missingLines, ["Code review has no note yet. Its note cell stays empty."])
        XCTAssertEqual(DailyNotesCopyPreview(rows: [preview.rows[0]]).heading, "Copies 1 row")
    }

    func testDraftCountsAndComparesTheNormalizedText() async {
        var draft = DailyNoteDraft(taskID: "t", date: "2025-01-01", expectedText: "Done", text: "Done")
        XCTAssertTrue(draft.isUnchanged)
        draft.text = "  Done\n"
        XCTAssertTrue(draft.isUnchanged, "Whitespace the core trims doesn't change the note.")
        draft.text = "Done!"
        XCTAssertFalse(draft.isUnchanged)
        XCTAssertNil(draft.counterText)
        let empty = DailyNoteDraft(taskID: "t", date: "2025-01-01", expectedText: nil, text: " ")
        XCTAssertTrue(empty.isUnchanged, "Blank text without a note saves nothing.")
    }

    func testFormatsTheLocalDateWithZeroPadding() async {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        XCTAssertEqual(
            DailyNotesStore.dateText(parseTimestamp("2025-03-05T04:59:00.000Z")!, calendar: calendar), "2025-03-04")
        XCTAssertEqual(
            DailyNotesStore.dateText(parseTimestamp("2025-03-05T05:00:00.000Z")!, calendar: calendar), "2025-03-05")
    }
}
