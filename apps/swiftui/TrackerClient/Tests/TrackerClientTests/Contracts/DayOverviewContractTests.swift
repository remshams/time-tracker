import Foundation
import XCTest
@testable import TrackerClient

final class DayOverviewContractTests: XCTestCase {
    /// Two days of the reply that `day_overview_tests.rs` in tracker-bridge pins: an empty day and a day with a
    /// worklog that continues from the day before, a running worklog, a gap and two task totals.
    private let reply = #"""
        {"days":[
          {"date":"2026-12-08","totalSeconds":0,"trackedSeconds":0,"untrackedSeconds":0,"firstStart":null,
           "lastEnd":null,"axis":{"startHour":8,"endHour":18},"segments":[],"gaps":[],"taskTotals":[],"projectTotals":[]},
          {"date":"2026-12-09","totalSeconds":16200,"trackedSeconds":16200,"untrackedSeconds":27000,
           "firstStart":"2026-12-08T23:00:00.000000Z","lastEnd":"2026-12-09T11:00:00.000000Z",
           "axis":{"startHour":0,"endHour":18},
           "segments":[
             {"taskId":"write","taskName":"Write","taskArchived":true,"projectId":null,"worklogId":"late","key":"late@2026-12-09",
              "start":"2026-12-08T23:00:00.000000Z","end":"2026-12-08T23:30:00.000000Z",
              "worklogStart":"2026-12-08T22:30:00.000000Z","worklogEnd":"2026-12-08T23:30:00.000000Z","startHour":0.0,
              "endHour":0.5,"seconds":1800,"offsetSeconds":1800,"continuesBefore":true,"continuesAfter":false,
              "running":false},
             {"taskId":"review","taskName":"Review","taskArchived":false,"projectId":"acme","worklogId":"morning",
              "key":"morning@2026-12-09","start":"2026-12-09T07:00:00.000000Z","end":"2026-12-09T11:00:00.000000Z",
              "worklogStart":"2026-12-09T07:00:00.000000Z","worklogEnd":null,"startHour":8.0,"endHour":12.0,"seconds":14400,"offsetSeconds":0,"continuesBefore":false,
              "continuesAfter":false,"running":true}],
           "gaps":[{"start":"2026-12-08T23:30:00.000000Z","end":"2026-12-09T07:00:00.000000Z","startHour":0.5,
                    "endHour":8.0,"seconds":27000}],
           "taskTotals":[{"taskId":"review","taskName":"Review","taskArchived":false,"projectId":"acme","seconds":14400},
                         {"taskId":"write","taskName":"Write","taskArchived":true,"projectId":null,"seconds":1800}],
           "projectTotals":[{"projectId":"acme","seconds":14400},{"projectId":null,"seconds":1800}]}
        ]}
        """#

    func testTheBridgeReplyDecodesIntoDaysSegmentsGapsAndTotals() throws {
        let overview = try JSONDecoder().decode(DayOverview.self, from: Data(reply.utf8))

        XCTAssertEqual(overview.days.map(\.id), ["2026-12-08", "2026-12-09"])
        let empty = overview.days[0]
        XCTAssertNil(empty.firstStart)
        XCTAssertNil(empty.lastEnd)
        XCTAssertEqual(empty.axis, DayOverviewAxis(startHour: 8, endHour: 18))
        XCTAssertTrue(empty.segments.isEmpty)

        let today = overview.days[1]
        XCTAssertEqual(today.totalSeconds, 16200)
        XCTAssertEqual(today.trackedSeconds, 16200)
        XCTAssertEqual(today.untrackedSeconds, 27000)
        XCTAssertEqual(today.firstStart, "2026-12-08T23:00:00.000000Z")
        XCTAssertEqual(today.lastEnd, "2026-12-09T11:00:00.000000Z")
        XCTAssertEqual(
            today.segments.first,
            DayOverviewSegment(
                worklogId: "late", key: "late@2026-12-09", taskId: "write", taskName: "Write", taskArchived: true,
                projectId: nil, start: "2026-12-08T23:00:00.000000Z", end: "2026-12-08T23:30:00.000000Z",
                worklogStart: "2026-12-08T22:30:00.000000Z", worklogEnd: "2026-12-08T23:30:00.000000Z", startHour: 0,
                endHour: 0.5, seconds: 1800, offsetSeconds: 1800, continuesBefore: true, continuesAfter: false,
                running: false))
        XCTAssertEqual(today.segments.map(\.id), ["late@2026-12-09", "morning@2026-12-09"])
        XCTAssertEqual(today.segments.map(\.running), [false, true])
        XCTAssertEqual(
            today.segments.map(\.worklog),
            [
                WorklogItem(
                    id: "late", taskId: "write", start: "2026-12-08T22:30:00.000000Z",
                    end: "2026-12-08T23:30:00.000000Z"),
                WorklogItem(id: "morning", taskId: "review", start: "2026-12-09T07:00:00.000000Z", end: nil),
            ])
        XCTAssertEqual(
            today.gaps,
            [
                DayOverviewGap(
                    start: "2026-12-08T23:30:00.000000Z", end: "2026-12-09T07:00:00.000000Z", startHour: 0.5,
                    endHour: 8, seconds: 27000)
            ])
        XCTAssertEqual(today.gaps.map(\.id), ["2026-12-08T23:30:00.000000Z"])
        XCTAssertEqual(
            today.taskTotals,
            [
                DayOverviewTaskTotal(
                    taskId: "review", taskName: "Review", taskArchived: false, projectId: "acme", seconds: 14400),
                DayOverviewTaskTotal(
                    taskId: "write", taskName: "Write", taskArchived: true, projectId: nil, seconds: 1800),
            ])
        XCTAssertEqual(today.taskTotals.map(\.id), ["review", "write"])
        XCTAssertEqual(
            today.projectTotals,
            [
                DayOverviewProjectTotal(projectId: "acme", seconds: 14400),
                DayOverviewProjectTotal(projectId: nil, seconds: 1800),
            ])
        XCTAssertEqual(today.projectTotals.map { today.taskTotals(in: $0).map(\.id) }, [["review"], ["write"]])
    }
}
