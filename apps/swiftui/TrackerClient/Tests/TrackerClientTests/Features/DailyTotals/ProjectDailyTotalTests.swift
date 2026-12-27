import Foundation
import XCTest
@testable import TrackerClient

/// Today's totals per project, which the Rust core adds up.
@MainActor
final class ProjectDailyTotalTests: XCTestCase {
    private let acme = ProjectItem(id: "acme", name: "Acme", archived: false)

    private func task(_ id: String, projectID: String?, archived: Bool = false) -> TaskItem {
        TaskItem(id: id, name: id, archived: archived, latestStart: nil, projectId: projectID)
    }

    private func start(_ tasks: [TaskItem], active: WorklogItem? = nil) async throws -> Fixture {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let fixture = Fixture(reports: true, calendar: calendar)
        try await fixture.start(
            TaskListResources(tasks: tasks, projects: [acme], active: active),
            rows: tasks.enumerated().map {
                TaskReportTotal(taskId: $1.id, durationMicroseconds: Int64($0 + 1) * 1_700_000)
            })
        return fixture
    }

    func testArchivedTasksCountAndTheRunningTaskKeepsCounting() async throws {
        let running = WorklogItem(id: "w", taskId: "a", start: "2025-01-01T00:00:00.000Z", end: nil)
        let fixture = try await start(
            [task("a", projectID: acme.id), task("b", projectID: acme.id, archived: true), task("c", projectID: nil)],
            active: running)
        defer { fixture.cleanup() }
        let totals = fixture.features.dailyTotals
        XCTAssertEqual(totals.projectSeconds(projectID: acme.id), 5, "1.7 and 3.4 seconds are 5.1, not 1 and 3.")
        XCTAssertEqual(totals.projectSeconds(projectID: nil), 5)
        XCTAssertNil(totals.projectSeconds(projectID: "other"))

        fixture.advanceClock(by: 60)
        totals.refreshTotals()
        XCTAssertEqual(totals.projectSeconds(projectID: acme.id), 65)
        XCTAssertEqual(totals.projectSeconds(projectID: nil), 5)
    }

    func testWithoutATaskInAProjectTheCoreIsntAsked() async throws {
        let fixture = try await start([task("a", projectID: nil)])
        defer { fixture.cleanup() }
        XCTAssertEqual(fixture.features.dailyTotals.projectTotals, [])
        XCTAssertEqual(fixture.rules.projectTotalsRequests, [])
    }

    func testARejectedRequestShowsNoTotals() async throws {
        let fixture = try await start([task("a", projectID: acme.id)])
        defer { fixture.cleanup() }
        XCTAssertNotEqual(fixture.features.dailyTotals.projectTotals, [])
        fixture.rules.projectTotalsAnswer = #"{"error":"Invalid project ID"}"#
        fixture.features.dailyTotals.refreshTotals()
        XCTAssertEqual(fixture.features.dailyTotals.projectTotals, [])
    }
}
