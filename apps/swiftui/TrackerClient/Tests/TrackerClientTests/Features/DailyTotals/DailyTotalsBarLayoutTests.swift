import Foundation
import XCTest
@testable import TrackerClient

private func assertWidths(
    _ actual: [Double], _ expected: [Double], file: StaticString = #filePath, line: UInt = #line
) {
    XCTAssertEqual(actual.count, expected.count, file: file, line: line)
    for (width, wanted) in zip(actual, expected) {
        XCTAssertEqual(width, wanted, accuracy: 1e-9, file: file, line: line)
    }
}

final class DailyTotalsBarLayoutTests: XCTestCase {
    @MainActor
    func testWideSharesSplitTheBarAfterTheGaps() async {
        let layout = DailyTotalsBarLayout(groups: [[0.75, 0.25]], width: 102, gap: 2, groupGap: 8, minimum: 4)
        XCTAssertEqual(layout.gap, 2)
        assertWidths(layout.widths.flatMap(\.self), [75, 25])
    }

    @MainActor
    func testNarrowSharesGetTheMinimumFromTheWiderOnes() async {
        let layout = DailyTotalsBarLayout(groups: [[0.99, 0.01]], width: 102, gap: 2, groupGap: 8, minimum: 4)
        assertWidths(layout.widths.flatMap(\.self), [96, 4])
    }

    @MainActor
    func testRaisingOneShareCanPushAnotherBelowTheMinimum() async {
        // Once the 0.03 share takes 4 points, the 0.04 share gets 0.04 / 0.97 of the other 96 points, 3.96, below the
        // minimum.
        let layout = DailyTotalsBarLayout(groups: [[0.93, 0.04, 0.03]], width: 104, gap: 2, groupGap: 8, minimum: 4)
        assertWidths(layout.widths.flatMap(\.self), [92, 4, 4])
    }

    @MainActor
    func testCrowdedBarDropsTheGapsAndShrinksTheMinimumToFit() async {
        let fractions = Array(repeating: 1.0 / 60, count: 60)
        let layout = DailyTotalsBarLayout(groups: [fractions], width: 240, gap: 2, groupGap: 8, minimum: 4)
        XCTAssertEqual(layout.gap, 0)
        assertWidths(layout.widths.flatMap(\.self), Array(repeating: 4, count: 60))
        let tighter = DailyTotalsBarLayout(groups: [fractions], width: 120, gap: 2, groupGap: 8, minimum: 4)
        assertWidths(tighter.widths.flatMap(\.self), Array(repeating: 2, count: 60))
        let total = tighter.widths.flatMap(\.self).reduce(0, +)
        XCTAssertEqual(total, 120, accuracy: 1e-9, "Every segment stays inside the bar.")
    }

    @MainActor
    func testTheGapStaysWhileTheMinimumWidthsAndGapsJustFit() async {
        // Ten segments of 4 points and nine gaps of 2 points fill 58 points exactly.
        let fractions = Array(repeating: 0.1, count: 10)
        XCTAssertEqual(DailyTotalsBarLayout(groups: [fractions], width: 58, gap: 2, groupGap: 8, minimum: 4).gap, 2)
        XCTAssertEqual(DailyTotalsBarLayout(groups: [fractions], width: 57, gap: 2, groupGap: 8, minimum: 4).gap, 0)
    }

    @MainActor
    func testZeroWidthAndZeroFractionsGiveFiniteWidths() async {
        let empty = DailyTotalsBarLayout(groups: [[0.5, 0.5]], width: 0, gap: 2, groupGap: 8, minimum: 4)
        XCTAssertEqual(empty.gap, 0)
        assertWidths(empty.widths.flatMap(\.self), [0, 0])
        let weightless = DailyTotalsBarLayout(groups: [[0, 0]], width: 100, gap: 2, groupGap: 8, minimum: 4)
        assertWidths(weightless.widths.flatMap(\.self), [4, 4])
    }

    @MainActor
    func testNoSharesHaveNoSegments() async {
        let layout = DailyTotalsBarLayout(groups: [], width: 100, gap: 2, groupGap: 8, minimum: 4)
        assertWidths(layout.widths.flatMap(\.self), [])
        XCTAssertEqual(layout.gap, 2)
    }

    @MainActor
    func testProjectsHaveTheWiderGapAndKeepTheirSegmentsTogether() async {
        // Two gaps of 2 and 8 points leave 100 points for the three segments.
        let layout = DailyTotalsBarLayout(groups: [[0.5, 0.25], [0.25]], width: 110, gap: 2, groupGap: 8, minimum: 4)
        XCTAssertEqual([layout.gap, layout.groupGap], [2, 8])
        XCTAssertEqual(layout.widths.map(\.count), [2, 1])
        assertWidths(layout.widths.flatMap(\.self), [50, 25, 25])
    }

    @MainActor
    func testTheWiderGapsCountForACrowdedBar() async {
        // Three segments of 4 points and gaps of 2 and 8 points fill 22 points exactly.
        let groups = [[0.4, 0.3], [0.3]]
        XCTAssertEqual(
            DailyTotalsBarLayout(groups: groups, width: 22, gap: 2, groupGap: 8, minimum: 4).groupGap, 8)
        let crowded = DailyTotalsBarLayout(groups: groups, width: 21, gap: 2, groupGap: 8, minimum: 4)
        XCTAssertEqual([crowded.gap, crowded.groupGap], [0, 0])
        XCTAssertEqual(crowded.widths.flatMap(\.self).reduce(0, +), 21, accuracy: 1e-9)
    }
}
