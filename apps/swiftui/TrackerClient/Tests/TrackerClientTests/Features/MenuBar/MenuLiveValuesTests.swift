import XCTest
@testable import TrackerClient

final class MenuLiveValuesTests: XCTestCase {
    @MainActor
    func testSecondTicksUpdateExistingValuesWithoutRequestsOrNavigationChanges() async throws {
        let fixture = Fixture(reports: true)
        defer { fixture.cleanup() }
        try await fixture.start(
            TaskListResources(tasks: [firstTask], active: activeWorklog),
            rows: [TaskReportTotal(taskId: firstTask.id, durationMicroseconds: 10_000_000)])
        let menu = MenuHarness(fixture, showDailyTotal: false)
        let observer = menu.observer
        observer.menuOpened()
        fixture.sync.setMenuVisible(true)
        try await menu.settled()
        let original = observer.content
        let requestCount = fixture.client.operations.count
        var valuesChanges = 0
        observer.onValuesChange = { valuesChanges += 1 }
        let timer = try XCTUnwrap(fixture.scheduler.display)
        fixture.clock.now.addTimeInterval(1)
        fixture.clock.uptime += 1
        timer.fire()
        try await menu.settled()
        XCTAssertEqual(observer.values.elapsedText?.text, "0:00:31")
        XCTAssertEqual(observer.values.totalText.text, "0:00:11")
        XCTAssertEqual(observer.values.taskDurationTexts.mapValues(\.text), [firstTask.id: "0:00:11"])
        XCTAssertEqual(observer.content, original)
        XCTAssertEqual(valuesChanges, 1)
        timer.fire()
        try await menu.settled()
        XCTAssertEqual(valuesChanges, 1, "An unchanged clock value must not redraw a field.")
        XCTAssertEqual(fixture.client.operations.count, requestCount)
    }

    @MainActor
    func testPollUpdatesOnlyCapturedTaskValuesAndRefreshesStructureAfterClosing() async throws {
        let fixture = Fixture(reports: true)
        defer { fixture.cleanup() }
        let resources = TaskListResources(tasks: [firstTask, secondTask], active: activeWorklog)
        try await fixture.start(
            resources,
            rows: [
                TaskReportTotal(
                    taskId: firstTask.id,
                    durationMicroseconds: 10_000_000)
            ])
        let menu = MenuHarness(fixture, showDailyTotal: true)
        let observer = menu.observer
        observer.menuOpened()
        let original = observer.content
        fixture.sync.refresh()
        let poll = try await fixture.client.next()
        poll.succeed(
            TaskListTotalsRefresh(
                taskList: resources,
                rows: [
                    TaskReportTotal(taskId: firstTask.id, durationMicroseconds: 20_000_000),
                    TaskReportTotal(taskId: secondTask.id, durationMicroseconds: 50_000_000),
                ]))
        let completed = Task { @MainActor in
            while fixture.client.hasPendingRequests && !Task.isCancelled { await Task.yield() }
        }
        try await fixture.taskValue(completed)
        try await menu.settled()
        XCTAssertEqual(observer.content, original)
        XCTAssertEqual(observer.values.totalText.text, "0:01:10")
        XCTAssertEqual(observer.values.taskDurationTexts.mapValues(\.text), [firstTask.id: "0:00:20"])
        observer.menuClosed()
        XCTAssertEqual(Set(observer.content.todayTasks.map(\.id)), [firstTask.id, secondTask.id])
        XCTAssertEqual(observer.values.taskDurationTexts[secondTask.id]?.text, "0:00:50")
    }

    @MainActor
    func testChangedOrStoppedWorklogCannotSupplyElapsedTimeToCapturedTask() async throws {
        for active in [
            WorklogItem?.none,
            WorklogItem(
                id: "replacement", taskId: firstTask.id,
                start: activeWorklog.start, end: nil),
        ] {
            let fixture = Fixture()
            defer { fixture.cleanup() }
            try await fixture.start(TaskListResources(tasks: [firstTask], active: activeWorklog))
            let menu = MenuHarness(fixture, showDailyTotal: true)
            let observer = menu.observer
            observer.menuOpened()
            fixture.sync.refresh()
            let poll = try await fixture.client.next()
            poll.succeed(TaskListResources(tasks: [firstTask], active: active))
            let history = try await fixture.client.next()
            history.succeed(emptyPage)
            let completed = Task { @MainActor in
                while fixture.client.hasPendingRequests && !Task.isCancelled { await Task.yield() }
            }
            try await fixture.taskValue(completed)
            try await menu.settled()
            XCTAssertEqual(observer.content.activeWorklogID, activeWorklog.id)
            XCTAssertNil(observer.values.elapsedText)
            observer.menuClosed()
            XCTAssertEqual(observer.content.activeWorklogID, active?.id)
            XCTAssertEqual(
                observer.values.elapsedText,
                active == nil ? nil : fixture.features.tracking.elapsedSeconds.map { DurationLineText(seconds: $0) })
        }
    }

    @MainActor
    func testConnectionChangeWithReusedIDsCannotUpdateCapturedMenuValues() async throws {
        let fixture = Fixture(reports: true)
        defer { fixture.cleanup() }
        let project = ProjectItem(id: "acme", name: "Acme", archived: false)
        let inProject = TaskItem(
            id: secondTask.id, name: secondTask.name, archived: false, latestStart: nil, projectId: project.id)
        let resources = TaskListResources(
            tasks: [firstTask, inProject], projects: [project], active: activeWorklog)
        try await fixture.start(
            resources,
            rows: [
                TaskReportTotal(
                    taskId: firstTask.id,
                    durationMicroseconds: 10_000_000),
                TaskReportTotal(taskId: inProject.id, durationMicroseconds: 20_000_000),
            ])
        let menu = MenuHarness(fixture, showDailyTotal: true)
        let observer = menu.observer
        observer.menuOpened()
        let connect = Task { await fixture.features.connection.connect(serverSettings) }
        let request = try await fixture.client.next()
        request.succeed(resources)
        let report = try await fixture.client.next()
        report.succeed(
            TaskListTotalsRefresh(
                taskList: resources,
                rows: [
                    TaskReportTotal(taskId: firstTask.id, durationMicroseconds: 900_000_000),
                    TaskReportTotal(taskId: inProject.id, durationMicroseconds: 800_000_000),
                ]))
        let history = try await fixture.client.next()
        history.succeed(emptyPage)
        let connected = try await fixture.taskValue(connect)
        XCTAssertTrue(connected)
        let completed = Task { @MainActor in
            while fixture.client.hasPendingRequests && !Task.isCancelled { await Task.yield() }
        }
        try await fixture.taskValue(completed)
        try await menu.settled()
        XCTAssertEqual(observer.content.connectionSettings, .local)
        XCTAssertNil(observer.values.elapsedText)
        XCTAssertEqual(observer.values.totalText.text, "Unavailable")
        XCTAssertEqual(observer.values.taskDurationTexts.mapValues(\.text), [firstTask.id: "-", inProject.id: "-"])
        XCTAssertEqual(observer.values.projectDurationTexts.map(\.text), ["-", "-"])
        XCTAssertEqual(
            observer.values.totalsExplanation,
            "The connection changed. Reopen the menu to see the current tracker.")
        observer.menuClosed()
        XCTAssertEqual(observer.content.connectionSettings, serverSettings)
        XCTAssertEqual(
            observer.values.elapsedText, fixture.features.tracking.elapsedSeconds.map { DurationLineText(seconds: $0) })
    }

    @MainActor
    func testCachedValuesKeepTheirMarkerAndCurrentExplanationWhileMenuStaysOpen() async throws {
        let fixture = Fixture(saved: serverSettings, reports: true)
        defer { fixture.cleanup() }
        try await fixture.start(
            TaskListResources(tasks: [firstTask], active: activeWorklog),
            rows: [TaskReportTotal(taskId: firstTask.id, durationMicroseconds: 90_000_000)])
        let menu = MenuHarness(fixture, showDailyTotal: true)
        let observer = menu.observer
        observer.menuOpened()
        fixture.sync.refresh()
        let poll = try await fixture.client.next()
        poll.fail(BridgeFailure(message: "Server unavailable", kind: "unavailable"))
        let completed = Task { @MainActor in
            while fixture.client.hasPendingRequests && !Task.isCancelled { await Task.yield() }
        }
        try await fixture.taskValue(completed)
        try await menu.settled()
        XCTAssertEqual(observer.content.dailyTotalsStatus, .current)
        XCTAssertEqual(observer.values.totalText.text, "~0:01:30")
        XCTAssertEqual(observer.values.totalText.seconds, ":30")
        XCTAssertEqual(observer.values.totalText.spoken, "about 1 minute")
        XCTAssertEqual(
            observer.values.totalsExplanation,
            "Today's total uses cached tracker state. Running time may be unconfirmed.")
        observer.menuClosed()
        XCTAssertEqual(observer.values.totalText.text, "~0:01:30")
    }
}
