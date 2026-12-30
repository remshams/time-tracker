import XCTest

@testable import TrackerClient

private func gap(_ startHour: Double, _ endHour: Double) -> DayOverviewGap {
    DayOverviewGap(
        start: "2026-12-09T00:00:00.000Z", end: "2026-12-09T00:00:00.000Z", startHour: startHour, endHour: endHour,
        seconds: Int((endHour - startHour) * 3600))
}

private func day(axis: (Int, Int), gaps: [DayOverviewGap] = []) -> DayOverviewDay {
    DayOverviewDay(
        date: "2026-12-09", totalSeconds: 0, trackedSeconds: 0, untrackedSeconds: 0, firstStart: nil, lastEnd: nil,
        axis: DayOverviewAxis(startHour: axis.0, endHour: axis.1), segments: [], gaps: gaps, taskTotals: [],
        projectTotals: [])
}

@MainActor
final class DayOverviewTimelineTests: XCTestCase {
    func testTheQuietHoursOutsideTheAxisFoldIntoBands() async {
        let timeline = DayOverviewTimeline(day: day(axis: (8, 18)))

        XCTAssertEqual(
            timeline.parts,
            [
                .fold(from: 0, to: 8, untrackedSeconds: nil), .hours(from: 8, to: 18),
                .fold(from: 18, to: 24, untrackedSeconds: nil),
            ])
        XCTAssertEqual(timeline.foldCount, 2)
        XCTAssertEqual(timeline.drawnHours, 10)
        XCTAssertEqual(timeline.labeledHours, Array(8...18))
    }

    func testAnAxisFromMidnightToMidnightHasNoBands() async {
        let timeline = DayOverviewTimeline(day: day(axis: (0, 24)))

        XCTAssertEqual(timeline.parts, [.hours(from: 0, to: 24)])
        XCTAssertEqual(timeline.foldCount, 0)
    }

    func testLongUntrackedTimeFoldsAndShorterGapsKeepTheirScale() async {
        let night = gap(0.75, 8.75)
        let lunch = gap(12, 13)
        let edge = gap(14, 17)
        let timeline = DayOverviewTimeline(day: day(axis: (0, 19), gaps: [night, lunch, edge]))

        XCTAssertEqual(
            timeline.parts,
            [
                .hours(from: 0, to: 1.25), .fold(from: 1.25, to: 8.25, untrackedSeconds: night.seconds),
                .hours(from: 8.25, to: 14.5), .fold(from: 14.5, to: 16.5, untrackedSeconds: edge.seconds),
                .hours(from: 16.5, to: 19), .fold(from: 19, to: 24, untrackedSeconds: nil),
            ])
        XCTAssertEqual(timeline.gaps, [lunch])
        XCTAssertEqual(timeline.drawnHours, 1.25 + 6.25 + 2.5)
        XCTAssertEqual(timeline.labeledHours, [0, 1, 9, 10, 11, 12, 13, 14, 17, 18, 19])
    }

    func testAGapJustUnderTheFoldLengthKeepsItsScale() async {
        let timeline = DayOverviewTimeline(day: day(axis: (8, 18), gaps: [gap(10, 12.99)]))

        XCTAssertEqual(timeline.gaps.count, 1)
        XCTAssertEqual(timeline.foldCount, 2)
    }

    func testOffsetsPlaceHoursToScaleAndInsideBandsInProportion() async {
        let timeline = DayOverviewTimeline(day: day(axis: (8, 18), gaps: [gap(10, 14)]))
        // Parts: fold 0–8, hours 8–10.5, fold 10.5–13.5, hours 13.5–18, fold 18–24.
        let offset = { (hour: Double) in timeline.offset(ofHour: hour, hourHeight: 40, foldHeight: 30) }

        XCTAssertEqual(offset(0), 0)
        XCTAssertEqual(offset(4), 15)
        XCTAssertEqual(offset(8), 30)
        XCTAssertEqual(offset(9.5), 90)
        XCTAssertEqual(offset(10.5), 130)
        XCTAssertEqual(offset(12), 145)
        XCTAssertEqual(offset(13.5), 160)
        XCTAssertEqual(offset(18), 340)
        XCTAssertEqual(offset(21), 355)
        XCTAssertEqual(offset(24), 370)
        XCTAssertEqual(offset(25), 370)
        XCTAssertEqual(timeline.height(hourHeight: 40, foldHeight: 30), 370)
    }

    func testTheHourHeightFillsTheSpaceWithinItsLimits() async {
        let timeline = DayOverviewTimeline(day: day(axis: (8, 18)))
        let fitted = { (available: Double) in
            timeline.fittedHourHeight(available: available, foldHeight: 30, minimum: 40, maximum: 64)
        }

        // Two bands take 60 points; the 10 hours share the rest, rounded down.
        XCTAssertEqual(fitted(565), 50)
        XCTAssertEqual(fitted(100), 40)
        XCTAssertEqual(fitted(2000), 64)
    }

    func testTheHourHeightOfADayWithoutDrawnHoursStaysFinite() async {
        let timeline = DayOverviewTimeline(day: day(axis: (8, 8)))

        XCTAssertEqual(timeline.fittedHourHeight(available: 100, foldHeight: 30, minimum: 10, maximum: 64), 40)
    }
}

private func segment(_ key: String, _ startHour: Double, _ endHour: Double) -> DayOverviewSegment {
    DayOverviewSegment(
        worklogId: key, key: "\(key)@2026-12-09", taskId: "t-\(key)", taskName: key, taskArchived: false,
        projectId: nil,
        start: "2026-12-09T00:00:00.000Z", end: "2026-12-09T00:00:00.000Z", worklogStart: "2026-12-09T00:00:00.000Z",
        worklogEnd: "2026-12-09T00:00:00.000Z", startHour: startHour, endHour: endHour,
        seconds: Int((endHour - startHour) * 3600), offsetSeconds: 0, continuesBefore: false, continuesAfter: false,
        running: false)
}

@MainActor
private func timeline(_ segments: [DayOverviewSegment], gaps: [DayOverviewGap] = []) -> DayOverviewTimeline {
    DayOverviewTimeline(
        day: DayOverviewDay(
            date: "2026-12-09", totalSeconds: 0, trackedSeconds: 0, untrackedSeconds: 0, firstStart: nil, lastEnd: nil,
            axis: DayOverviewAxis(startHour: 8, endHour: 18), segments: segments, gaps: gaps, taskTotals: [],
            projectTotals: []))
}

@MainActor
final class DayOverviewTimelineLatestEndTests: XCTestCase {
    func testTheLatestEndLiesWhereItsHourIsDrawn() async {
        // Two 30-point bands around 10 hours of 40 points make 460 points; 11:00 is drawn at 30 + 3 * 40.
        // The worklog that starts last ends before the one it overlaps.
        let timeline = timeline([segment("long", 9, 11), segment("short", 9.5, 10)])

        XCTAssertEqual(timeline.latestEndFraction(hourHeight: 40, foldHeight: 30), 150.0 / 460, accuracy: 1e-9)
    }

    func testTheLatestEndOfADayWithoutWorklogsIsItsBottom() async {
        XCTAssertEqual(timeline([]).latestEndFraction(hourHeight: 40, foldHeight: 30), 1)
    }
}

@MainActor
final class DayOverviewTimelineEarliestStartTests: XCTestCase {
    /// The scroll offset at which a scroll view of `visibleHeight` points opens. Two 30-point bands around 10 hours of
    /// 40 points and 10 points of padding on both sides make 480 points of content.
    private func openingOffset(_ segments: [DayOverviewSegment], visibleHeight: Double) -> Double {
        timeline(segments).earliestStartAnchor(
            hourHeight: 40, foldHeight: 30, padding: 10, visibleHeight: visibleHeight) * (480 - visibleHeight)
    }

    func testAPastDayOpensAtItsEarliestStart() async {
        // 11:00 is drawn at 30 + 3 * 40. The clock can go back, so the first segment isn't always the highest.
        let segments = [segment("later", 12, 13), segment("earliest", 11, 11.5)]

        XCTAssertEqual(openingOffset(segments, visibleHeight: 200), 150, accuracy: 1e-9)
    }

    func testALateStartOpensAtTheBottom() async {
        XCTAssertEqual(openingOffset([segment("late", 17, 18)], visibleHeight: 200), 280, accuracy: 1e-9)
    }

    func testADayThatFitsAndADayWithoutWorklogsOpenAtTheTop() async {
        let fits = timeline([segment("a", 11, 12)])
        for visibleHeight in [480.0, 600] {
            XCTAssertEqual(
                fits.earliestStartAnchor(hourHeight: 40, foldHeight: 30, padding: 10, visibleHeight: visibleHeight), 0)
        }
        XCTAssertEqual(openingOffset([], visibleHeight: 200), 0)
    }
}

extension DayOverviewTimeline {
    fileprivate func lanes(hourHeight: Double, minimumBlock: Double) -> [String: Lane] {
        placement(hourHeight: hourHeight, foldHeight: 30, minimumBlock: minimumBlock, labeledGap: 18).lanes
    }
}

@MainActor
final class DayOverviewTimelineGapTests: XCTestCase {
    /// Places a worklog from 9:00 to `end`, a gap up to `next` and a worklog after it. 9:00 is drawn at 30 + 64 points,
    /// and a block is at least 18 points tall.
    private func placement(end: Double, next: Double) -> DayOverviewTimeline.Placement {
        timeline([segment("a", 9, end), segment("b", next, 12)], gaps: [gap(end, next)])
            .placement(hourHeight: 64, foldHeight: 30, minimumBlock: 18, labeledGap: 18)
    }

    func testAMarkFillsItsGap() async throws {
        let mark = try XCTUnwrap(placement(end: 9.5, next: 10).gaps.first)

        XCTAssertEqual(mark.top, 126)
        XCTAssertEqual(mark.height, 32)
        XCTAssertEqual(mark.lane, .fullWidth)
    }

    func testAMarkStartsBelowAShortBlockThatReachesIntoItsGap() async throws {
        // The block is drawn from 94 to 112. The gap ends at 130, which leaves exactly the 18 points a label needs.
        let placement = placement(end: 9.125, next: 9.5625)
        let mark = try XCTUnwrap(placement.gaps.first)

        XCTAssertEqual(mark.top, 112)
        XCTAssertEqual(mark.height, 18)
        XCTAssertEqual(mark.lane, .fullWidth)
        XCTAssertEqual(placement.lanes["a@2026-12-09"], .fullWidth)
    }

    func testAMarkWithTooLittleRoomBelowAShortBlockSitsNextToIt() async throws {
        // The whole gap is 18 points tall, just enough for a label.
        let placement = placement(end: 9.125, next: 9.40625)
        let mark = try XCTUnwrap(placement.gaps.first)

        XCTAssertEqual(mark.top, 102)
        XCTAssertEqual(mark.height, 18)
        XCTAssertEqual(mark.lane, DayOverviewTimeline.Lane(index: 1, count: 2))
        XCTAssertEqual(placement.lanes["a@2026-12-09"], DayOverviewTimeline.Lane(index: 0, count: 2))
        XCTAssertEqual(placement.lanes["b@2026-12-09"], .fullWidth)
    }

    func testAGapTooShortForItsLengthTakesNoLane() async throws {
        // 16 points are too low for a label anyway. The mark keeps them all, so VoiceOver still finds it.
        let short = placement(end: 9.125, next: 9.375)
        XCTAssertEqual(short.gaps.first?.top, 102)
        XCTAssertEqual(short.gaps.first?.height, 16)
        XCTAssertEqual(short.gaps.first?.lane, .fullWidth)
        XCTAssertEqual(short.lanes["a@2026-12-09"], .fullWidth)
    }

    func testEachMarkTakesItsOwnLane() async throws {
        let day = timeline(
            [segment("a", 9, 9.125), segment("b", 9.5, 10), segment("c", 11, 11.125), segment("d", 11.5, 12)],
            gaps: [gap(9.125, 9.5), gap(10, 11), gap(11.125, 11.5)])
        let gaps = day.placement(hourHeight: 64, foldHeight: 30, minimumBlock: 18, labeledGap: 18).gaps

        XCTAssertEqual(gaps.map(\.lane.count), [2, 1, 2])
        XCTAssertEqual(gaps.map(\.gap.startHour), [9.125, 10, 11.125])
    }
}

@MainActor
final class DayOverviewTimelineFoldLabelTests: XCTestCase {
    /// Places `segments` with bands 30 points tall. Their labels take the 18 points from 6 to 24, and a block is at
    /// least 18 points tall.
    private func placement(
        _ segments: [DayOverviewSegment], gaps: [DayOverviewGap] = [], hourHeight: Double = 60
    ) -> DayOverviewTimeline.Placement {
        timeline(segments, gaps: gaps)
            .placement(hourHeight: hourHeight, foldHeight: 30, minimumBlock: 18, labeledGap: 18)
    }

    func testTheLabelSitsNextToAShortBlockThatReachesIntoItsBand() async {
        // The block's minute ends at 18:00, so 17 of its points reach into the band.
        let placement = placement([segment("a", 17 + 59.0 / 60, 18)])

        XCTAssertEqual(placement.lanes["a@2026-12-09"], DayOverviewTimeline.Lane(index: 0, count: 2))
        XCTAssertEqual(placement.foldLabels, [0: .fullWidth, 2: DayOverviewTimeline.Lane(index: 1, count: 2)])
    }

    func testABlockThatStopsAboveTheLabelKeepsTheWholeWidth() async {
        // 12 minutes are 12 points, so the block ends 6 points into the band, where the label starts.
        let above = placement([segment("a", 17.8, 18)])
        XCTAssertEqual(above.lanes["a@2026-12-09"], .fullWidth)
        XCTAssertEqual(above.foldLabels[2], .fullWidth)

        // A minute less reaches a point further.
        let into = placement([segment("a", 17 + 49.0 / 60, 18)])
        XCTAssertEqual(into.foldLabels[2], DayOverviewTimeline.Lane(index: 1, count: 2))
    }

    func testAShortBlockBeforeAFoldInTheMiddleOfTheDayLeavesItsLabelAlone() async {
        // At the smallest scale, half an hour before the fold is 15 points, so the block reaches 3 points into it.
        let night = gap(9, 13)
        let placement = placement(
            [segment("a", 9 - 1.0 / 3600, 9), segment("b", 13, 14)], gaps: [night], hourHeight: 30)

        XCTAssertEqual(placement.foldLabels, [0: .fullWidth, 2: .fullWidth, 4: .fullWidth])
        XCTAssertEqual(placement.lanes["a@2026-12-09"], .fullWidth)
    }

    func testAGapsMarkAndABandsLabelEachTakeTheirOwnLane() async {
        // Both minutes leave no room below them, for the mark of 20 points and for the label.
        let gap = gap(17 + 39.0 / 60, 17 + 59.0 / 60)
        let placement = placement(
            [segment("a", 17 + 38.0 / 60, 17 + 39.0 / 60), segment("b", 17 + 59.0 / 60, 18)], gaps: [gap])

        XCTAssertEqual(placement.gaps.map(\.lane), [DayOverviewTimeline.Lane(index: 1, count: 2)])
        XCTAssertEqual(placement.foldLabels, [0: .fullWidth, 2: DayOverviewTimeline.Lane(index: 1, count: 2)])
    }
}

@MainActor
final class DayOverviewTimelineLaneTests: XCTestCase {
    func testOverlappingSegmentsShareTheWidthAndTheOthersKeepIt() async {
        let segments = [
            segment("a", 9, 11), segment("b", 9.5, 10), segment("c", 10, 10.5), segment("d", 10.25, 12),
            segment("e", 12, 13), segment("f", 14, 15),
        ]
        let lanes = timeline(segments).lanes(hourHeight: 40, minimumBlock: 0)
        let laneList = segments.map { lanes[$0.key] }

        // a runs through b, c and d; b ends where c starts, so c takes b's column; d needs a third column.
        XCTAssertEqual(
            laneList.map { $0?.index }, [0, 1, 1, 2, 0, 0], "e starts where the group ends, so it starts a new one.")
        XCTAssertEqual(laneList.map { $0?.count }, [3, 3, 3, 3, 1, 1])
        XCTAssertNil(lanes["missing"])
        XCTAssertEqual(DayOverviewTimeline.Lane.fullWidth, DayOverviewTimeline.Lane(index: 0, count: 1))
    }

    func testAShortBlockDrawnTallerThanItsTimeKeepsItsOwnColumn() async {
        // Five minutes at 40 points an hour draw 3.3 points; the minimum height draws 18, into the next worklog.
        let segments = [segment("short", 9, 9 + 5.0 / 60), segment("next", 9 + 5.0 / 60, 10)]
        let drawn = timeline(segments).lanes(hourHeight: 40, minimumBlock: 18)
        XCTAssertEqual(segments.map { drawn[$0.key]?.index }, [0, 1])
        XCTAssertEqual(segments.map { drawn[$0.key]?.count }, [2, 2])

        // At 240 points an hour the short worklog is 20 points tall, so the next one starts below it.
        let tall = timeline(segments).lanes(hourHeight: 240, minimumBlock: 18)
        XCTAssertEqual(segments.map { tall[$0.key]?.count }, [1, 1])
    }

    func testABlockExactlyTheMinimumHeightKeepsTheWholeWidth() async {
        // 27 minutes at 40 points an hour are 18 points, but after the 30-point fold the end lands a rounding error
        // above the start plus 18.
        let segments = [segment("a", 8, 8 + 27.0 / 60), segment("b", 8 + 27.0 / 60, 9)]
        let lanes = timeline(segments).lanes(hourHeight: 40, minimumBlock: 18)
        XCTAssertEqual(segments.map { lanes[$0.key]?.count }, [1, 1])

        // Blocks that overlap by a whole point still share the width.
        let overlapping = [segment("a", 8, 8 + 27.0 / 60), segment("b", 8 + 25.5 / 60, 9)]
        let shared = timeline(overlapping).lanes(hourHeight: 40, minimumBlock: 18)
        XCTAssertEqual(overlapping.map { shared[$0.key]?.count }, [2, 2])

        // b starts where a ends, so a closes its group alone even though c then overlaps b.
        let three = [segment("a", 8, 8 + 27.0 / 60), segment("b", 8 + 27.0 / 60, 9), segment("c", 8 + 40.0 / 60, 9)]
        let grouped = timeline(three).lanes(hourHeight: 40, minimumBlock: 18)
        XCTAssertEqual(three.map { grouped[$0.key]?.count }, [1, 2, 2])
    }

    func testLanesFollowTheDrawnOrderWhenTheClockGoesBack() async {
        // When the clock goes back an hour, an hour of local time comes twice. Here the third worklog in time starts
        // at the same local hour as the first, so it overlaps that one although it comes last.
        let segments = [
            segment("a", 9, 9 + 5.0 / 60), segment("b", 9 + 50.0 / 60, 9 + 55.0 / 60), segment("c", 9, 9.5),
        ]
        let lanes = timeline(segments).lanes(hourHeight: 40, minimumBlock: 18)
        XCTAssertEqual(segments.map { lanes[$0.key]?.index }, [0, 0, 1])
        XCTAssertEqual(segments.map { lanes[$0.key]?.count }, [2, 1, 2])
    }
}
