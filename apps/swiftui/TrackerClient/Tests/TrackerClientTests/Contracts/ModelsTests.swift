import Foundation
import XCTest
@testable import TrackerClient

@MainActor
final class ModelsTests: XCTestCase {
    func testConnectionModeLabelsNameLocalStorageAndServer() async {
        XCTAssertEqual(ConnectionMode.local.label, "Local database")
        XCTAssertEqual(ConnectionMode.server.label, "Server")
    }

    func testTaskListDecodesRustFieldsAndFractionalTimestamps() async throws {
        let json =
            #"{"tasks":[{"id":"task-one","name":"First task","archived":false,"latestStart":"2024-12-31T23:59:30.123456Z","projectId":"project-one"}],"projects":[{"id":"project-one","name":"Globex","archived":true}],"active":{"id":"worklog-one","taskId":"task-one","start":"2024-12-31T23:59:30.123456Z","end":null}}"#
        let resources = try JSONDecoder().decode(TaskListResources.self, from: Data(json.utf8))
        XCTAssertEqual(resources.tasks.map(\.id), ["task-one"])
        XCTAssertEqual(resources.tasks.first?.projectId, "project-one")
        XCTAssertEqual(resources.projects, [ProjectItem(id: "project-one", name: "Globex", archived: true)])
        XCTAssertEqual(resources.tasks.first?.latestStart, resources.active?.start)
        XCTAssertEqual(resources.active?.taskId, "task-one")
        XCTAssertNil(resources.active?.end)
        let instant = try XCTUnwrap(parseTimestamp(resources.active?.start))
        XCTAssertEqual(instant.timeIntervalSince1970, 1_735_689_570.123456, accuracy: 0.001)
    }

    func testTotalsRefreshDecodesTheTaskListAndTheReport() async throws {
        let json =
            #"{"taskList":{"tasks":[],"projects":[],"active":null},"report":{"rows":[],"now":"2025-01-01T00:00:00Z"}}"#
        let refresh = try JSONDecoder().decode(TaskListTotalsRefresh.self, from: Data(json.utf8))
        XCTAssertEqual(refresh.taskList, TaskListResources(tasks: [], active: nil))
        XCTAssertEqual(refresh.report, TrackerReport(rows: [], now: "2025-01-01T00:00:00Z"))
    }

    func testFocusedCommandAndReportPayloadsDecodeWithoutTaskLists() async throws {
        let taskJSON =
            #"{"task":{"id":"created","name":"Created task","archived":false,"latestStart":null}}"#
        let task = try JSONDecoder().decode(TaskCommandResult.self, from: Data(taskJSON.utf8))
        XCTAssertEqual(task.task.id, "created")
        let trackingJSON = #"{"active":null,"stopped":null,"didStop":false}"#
        let tracking = try JSONDecoder().decode(TrackingCommandResult.self, from: Data(trackingJSON.utf8))
        XCTAssertEqual(tracking, TrackingCommandResult(active: nil))
        let reportJSON =
            #"{"rows":[{"taskId":"metadata-not-loaded","durationMicroseconds":12}],"now":"2025-01-01T00:00:00Z"}"#
        let report = try JSONDecoder().decode(TrackerReport.self, from: Data(reportJSON.utf8))
        XCTAssertEqual(report.rows.first?.taskId, "metadata-not-loaded")
        XCTAssertEqual(report.now, "2025-01-01T00:00:00Z")
    }

    func testHistoryDecodesOpaqueCursorAndResetFlag() async throws {
        let json =
            #"{"worklogs":[{"id":"worklog-one","taskId":"task-one","start":"2024-12-30T09:00:00.000000Z","end":"2024-12-30T10:00:00.000000Z"}],"nextCursor":"{\"taskId\":\"task-one\"}","reset":true}"#
        let page = try JSONDecoder().decode(HistoryPage.self, from: Data(json.utf8))
        XCTAssertEqual(page.worklogs.first?.end, "2024-12-30T10:00:00.000000Z")
        XCTAssertEqual(page.nextCursor, #"{"taskId":"task-one"}"#)
        XCTAssertTrue(page.reset)
    }

    func testMalformedResourcesCannotBecomeConfirmedIdleState() async {
        for json in [
            #"{}"#, #"{"tasks":[],"projects":[]}"#, #"{"tasks":[],"active":null}"#, #"{"projects":[],"active":null}"#,
            #"{"tasks":[],"projects":[],"active":{"id":"worklog-one"}}"#,
        ] {
            XCTAssertThrowsError(try JSONDecoder().decode(TaskListResources.self, from: Data(json.utf8)))
        }
    }
}
