import XCTest
@testable import TrackerClient

/// The projects in the menu: the running task's, each row's, and their time below the total.
@MainActor
final class MenuProjectTests: XCTestCase {
    private let acme = ProjectItem(id: "acme", name: "Acme", archived: false)
    private let globex = ProjectItem(id: "globex", name: "Globex", archived: false)

    /// `firstTask` runs and has 10 seconds today.
    private func start(
        first: String?, second: String?, secondMinutes: Int64 = 0, archivedMinutes: Int64 = 0
    ) async throws -> (Fixture, MenuHarness) {
        let fixture = Fixture(reports: true)
        let tasks = [(firstTask, first), (secondTask, second), (archivedTask, nil)].map { task, projectID in
            TaskItem(
                id: task.id, name: task.name, archived: task.archived, latestStart: nil, projectId: projectID)
        }
        let durations = [
            (firstTask, 10_000_000), (secondTask, secondMinutes * 60_000_000),
            (archivedTask, archivedMinutes * 60_000_000),
        ]
        try await fixture.start(
            TaskListResources(tasks: tasks, projects: [acme, globex], active: activeWorklog),
            rows: durations.filter { $0.1 > 0 }.map { TaskReportTotal(taskId: $0.0.id, durationMicroseconds: $0.1) })
        let menu = MenuHarness(fixture, showDailyTotal: false)
        menu.menuOpened()
        return (fixture, menu)
    }

    private func rows(_ content: TrackerMenuContent) -> [String] {
        content.projects.map { "\($0.name) \($0.durationText.text)" }
    }

    func testProjectsWithTimeTodayFollowTheTotalAndNoProjectComesLast() async throws {
        let (fixture, menu) = try await start(
            first: acme.id, second: globex.id, secondMinutes: 2, archivedMinutes: 5)
        defer { fixture.cleanup() }
        let content = menu.observer.content
        XCTAssertEqual(rows(content), ["Globex 0:02:00", "Acme 0:00:10", "No project 0:05:00"])
        XCTAssertEqual(content.runningProjectName, "Acme")
        XCTAssertEqual(content.todayTasks.map(\.projectName), [nil, "Acme", "Globex"])
    }

    func testWithoutTimeInAProjectTheTotalStandsAlone() async throws {
        let (fixture, menu) = try await start(first: nil, second: acme.id)
        defer { fixture.cleanup() }
        let content = menu.observer.content
        XCTAssertEqual(rows(content), [])
        XCTAssertNil(content.runningProjectName)
        XCTAssertEqual(content.otherTasks.map(\.projectName), ["Acme"], "Start tracking names the project too.")
    }

    func testAnOpenMenuCountsTheRunningProjectAndKeepsItsRows() async throws {
        let (fixture, menu) = try await start(first: acme.id, second: globex.id, secondMinutes: 2)
        defer { fixture.cleanup() }
        let timer = try XCTUnwrap(fixture.scheduler.display)
        // Acme overtakes Globex, but the open menu keeps the order of its rows.
        fixture.clock.now.addTimeInterval(180)
        fixture.clock.uptime += 180
        timer.fire()
        try await menu.settled()
        XCTAssertEqual(menu.observer.values.projectDurationTexts.map(\.text), ["0:02:00", "0:03:10"])
        XCTAssertEqual(rows(menu.observer.content), ["Globex 0:02:00", "Acme 0:00:10"])
    }
}
