import Foundation
import XCTest
@testable import TrackerClient

final class TrackingTests: XCTestCase {
    @MainActor
    func testTaskEligibilityAndAtomicSwitchDoNotDependOnSelection() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        XCTAssertFalse(fixture.trackingAvailability.canStart(taskID: secondTask.id))
        let tasks = [firstTask, secondTask, archivedTask]
        try await fixture.start(TaskListResources(tasks: tasks, active: activeWorklog))
        XCTAssertEqual(fixture.features.taskCatalog.selectedTaskID, firstTask.id)
        XCTAssertFalse(fixture.canStartSelectedTask)
        XCTAssertTrue(fixture.trackingAvailability.canStart(taskID: secondTask.id))
        let operationCount = fixture.client.operations.count
        for taskID in [firstTask.id, archivedTask.id, "missing-task"] {
            XCTAssertFalse(fixture.trackingAvailability.canStart(taskID: taskID))
            fixture.features.tracking.startTracking(taskID: taskID)
        }
        XCTAssertEqual(fixture.client.operations.count, operationCount)

        fixture.features.tracking.startTracking(taskID: secondTask.id)
        XCTAssertFalse(fixture.trackingAvailability.canStart(taskID: secondTask.id))
        let switched = WorklogItem(
            id: "switched-worklog", taskId: secondTask.id,
            start: "2025-01-01T00:00:00.000Z", end: nil)
        let start = try await fixture.client.next()
        XCTAssertEqual(
            start.operation,
            .start(
                task: secondTask.id, expected: activeWorklog.id,
                at: "2025-01-01T00:00:00.000Z"))
        start.succeed(TaskListResources(tasks: tasks, active: switched))
        let history = try await fixture.client.next()
        XCTAssertEqual(history.operation, .history(task: firstTask.id, cursor: nil))
        history.succeed(emptyPage)
        try await fixture.settled()
        XCTAssertEqual(
            Array(fixture.client.operations.dropFirst(operationCount)),
            [start.operation, .refresh(fixture.features.connection.settings), history.operation],
            "Switching tasks must delegate one atomic start command without a separate stop.")
        XCTAssertEqual(fixture.features.taskCatalog.selectedTaskID, firstTask.id)
        XCTAssertTrue(fixture.canStartSelectedTask)
        XCTAssertTrue(fixture.trackingAvailability.canStart(taskID: firstTask.id))
        XCTAssertFalse(fixture.trackingAvailability.canStart(taskID: secondTask.id))
    }

    @MainActor
    func testTaskEligibilityAllowsRefreshButRejectsFailedState() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        try await fixture.start(TaskListResources(tasks: [firstTask, secondTask], active: nil))
        XCTAssertTrue(fixture.trackingAvailability.canStart(taskID: secondTask.id))
        fixture.sync.refresh()
        let refresh = try await fixture.client.next()
        XCTAssertTrue(fixture.trackingAvailability.canStart(taskID: secondTask.id))
        let operationCount = fixture.client.operations.count
        refresh.fail(BridgeFailure(message: "Tracker offline", kind: "unavailable"))
        try await fixture.settled()
        XCTAssertTrue(fixture.features.connection.stale)
        XCTAssertFalse(fixture.trackingAvailability.canStart(taskID: secondTask.id))
        fixture.features.tracking.startTracking(taskID: secondTask.id)
        XCTAssertEqual(fixture.client.operations.count, operationCount)
        fixture.features.tracking.startTracking(taskID: secondTask.id)
        XCTAssertEqual(fixture.client.operations.count, operationCount)
    }

    @MainActor
    func testStartCapturesExpectedActiveIDAndClickTimeAndIgnoresDoubleClick() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        try await fixture.start(TaskListResources(tasks: [firstTask, secondTask, archivedTask], active: activeWorklog))
        fixture.features.tracking.startTracking(taskID: secondTask.id)
        fixture.clock.now.addTimeInterval(120)
        fixture.features.tracking.startTracking(taskID: secondTask.id)
        let request = try await fixture.client.next()
        XCTAssertEqual(
            request.operation,
            .start(
                task: secondTask.id, expected: activeWorklog.id,
                at: "2025-01-01T00:00:00.000Z"))
        XCTAssertFalse(fixture.trackingAvailability.canStop)
        request.succeed(TaskListResources(tasks: [firstTask, secondTask, archivedTask], active: activeWorklog))
        try await fixture.settledAfterHistoryReload()
        XCTAssertEqual(
            fixture.client.operations.filter {
                if case .start = $0 { return true }; return false
            }.count, 1)
    }

    @MainActor
    func testStartFromIdleCapturesNilExpectedIDAndRejectsArchivedTask() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        try await fixture.start(TaskListResources(tasks: [firstTask, archivedTask], active: nil))
        XCTAssertTrue(fixture.canStartSelectedTask)
        fixture.features.tracking.startTracking(taskID: archivedTask.id)
        XCTAssertEqual(fixture.client.operations.count, 2)
        fixture.features.tracking.startTracking(taskID: firstTask.id)
        let request = try await fixture.client.next()
        XCTAssertEqual(
            request.operation,
            .start(
                task: firstTask.id, expected: nil,
                at: "2025-01-01T00:00:00.000Z"))
        request.succeed(TaskListResources(tasks: [firstTask, archivedTask], active: nil))
        try await fixture.settled()
    }

    @MainActor
    func testStopRejectsOldWorklogIDAndUsesClickTime() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        try await fixture.start(TaskListResources(tasks: [firstTask], active: activeWorklog))
        fixture.features.tracking.stopTracking(worklogID: oldWorklog.id)
        XCTAssertEqual(fixture.client.operations.count, 2)
        fixture.features.tracking.stopTracking(worklogID: activeWorklog.id)
        fixture.clock.now.addTimeInterval(30)
        let request = try await fixture.client.next()
        XCTAssertEqual(request.operation, .stop(worklog: activeWorklog.id, at: "2025-01-01T00:00:00.000Z"))
        request.succeed(TaskListResources(tasks: [firstTask], active: nil))
        let history = try await fixture.client.next()
        history.succeed(emptyPage)
        try await fixture.settled()
        XCTAssertFalse(fixture.trackingAvailability.canStop)
    }

    @MainActor
    func testUncertainFailureShowsMessageAndReloadsBeforeEnablingTracking() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        try await fixture.start(TaskListResources(tasks: [firstTask, secondTask], active: activeWorklog))
        fixture.features.tracking.startTracking(taskID: secondTask.id)
        let write = try await fixture.client.next()
        write.fail(BridgeFailure(message: "Response lost", kind: "unavailable", uncertain: true))
        let confirmation = try await fixture.client.next()
        XCTAssertEqual(confirmation.operation, .refresh(fixture.features.connection.settings))
        XCTAssertFalse(fixture.trackingAvailability.canStop)
        XCTAssertFalse(fixture.trackingAvailability.canStart(taskID: secondTask.id))
        fixture.features.tracking.stopTracking(worklogID: activeWorklog.id)
        XCTAssertEqual(fixture.client.operations.count, 4)
        confirmation.succeed(TaskListResources(tasks: [firstTask, secondTask], active: activeWorklog))
        try await fixture.settled()
        XCTAssertFalse(fixture.features.connection.stale)
        XCTAssertTrue(fixture.trackingAvailability.canStop)
        XCTAssertEqual(
            fixture.features.tracking.recordedError,
            "Could not confirm the change. Check the reloaded data before trying again. Response lost")
        fixture.features.tracking.dismissError()
        XCTAssertNil(fixture.features.tracking.recordedError)
    }

    @MainActor
    func testFailedReloadRetainsResourcesAndDisablesWrites() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        try await fixture.start(TaskListResources(tasks: [firstTask, secondTask], active: activeWorklog))
        fixture.features.tracking.startTracking(taskID: secondTask.id)
        let write = try await fixture.client.next()
        write.fail(BridgeFailure(message: "Write response lost", uncertain: true))
        let confirmation = try await fixture.client.next()
        XCTAssertEqual(confirmation.operation, .refresh(fixture.features.connection.settings))
        XCTAssertNil(fixture.features.tracking.error, "The error waits for the reload.")
        confirmation.fail(BridgeFailure(message: "Confirmation offline", kind: "unavailable"))
        try await fixture.settled()
        XCTAssertEqual(fixture.features.tracking.active, activeWorklog)
        XCTAssertTrue(fixture.features.connection.stale)
        XCTAssertFalse(fixture.canStartSelectedTask)
        XCTAssertFalse(fixture.trackingAvailability.canStop)
        XCTAssertEqual(
            fixture.features.tracking.recordedError,
            "Could not confirm the change. Check the reloaded data before trying again. Write response lost")
        XCTAssertEqual(fixture.features.connection.failure, "Confirmation offline")
        XCTAssertEqual(fixture.features.tracking.error, fixture.features.tracking.recordedError)
        XCTAssertFalse(fixture.features.tracking.isSubmitting)
    }

    @MainActor
    func testRejectedTrackingReloadsKeepsOtherFeaturesUsableAndManualRetryUsesNewTime() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        let resources = TaskListResources(tasks: [firstTask, secondTask], active: activeWorklog)
        try await fixture.start(resources)
        fixture.features.tracking.startTracking(taskID: secondTask.id)
        let rejected = try await fixture.client.next()
        rejected.fail(BridgeFailure(message: "The active timer changed"))
        let reload = try await fixture.client.next()
        XCTAssertEqual(reload.operation, .refresh(.local))
        XCTAssertEqual(fixture.features.tracking.recordedError, "The active timer changed")
        XCTAssertFalse(fixture.trackingAvailability.canStart(taskID: secondTask.id))
        XCTAssertFalse(fixture.trackingAvailability.canStop)
        XCTAssertTrue(fixture.features.presentationGate.canPresent)
        reload.succeed(resources)
        try await fixture.settled()
        XCTAssertTrue(fixture.trackingAvailability.canStart(taskID: secondTask.id))
        XCTAssertTrue(fixture.trackingAvailability.canStop)
        XCTAssertEqual(fixture.client.operations.count, 4)
        fixture.clock.now.addTimeInterval(10)
        fixture.features.tracking.startTracking(taskID: secondTask.id)
        XCTAssertNil(fixture.features.tracking.recordedError)
        let retried = try await fixture.client.next()
        XCTAssertEqual(
            retried.operation,
            .start(task: secondTask.id, expected: activeWorklog.id, at: "2025-01-01T00:00:10.000Z"))
        retried.succeed(resources)
        try await fixture.settled()
        XCTAssertTrue(fixture.trackingAvailability.canStop)
        XCTAssertTrue(fixture.trackingAvailability.canStart(taskID: secondTask.id))
    }

    @MainActor
    func testDisplayTickNotifiesOnlyTimerReadersWhenTheShownSecondChanges() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        fixture.sync.setWindowVisible(true)
        try await fixture.start(TaskListResources(tasks: [firstTask], active: activeWorklog))
        XCTAssertEqual(fixture.features.tracking.elapsedSeconds, 30)
        let probes = TrackingProbes(fixture.features.tracking)

        fixture.clock.uptime += 0.4
        fixture.scheduler.display?.fire()
        XCTAssertEqual(probes.changed(), [])
        fixture.clock.uptime += 0.6
        fixture.scheduler.display?.fire()
        XCTAssertEqual(probes.changed(), ["elapsedSeconds"])
        XCTAssertEqual(fixture.features.tracking.elapsedSeconds, 31)
    }

    @MainActor
    func testRunningEndIsTheStartPlusTheElapsedSeconds() async throws {
        let idle = Fixture()
        defer { idle.cleanup() }
        try await idle.start(TaskListResources(tasks: [firstTask], active: nil))
        XCTAssertNil(idle.features.tracking.runningEnd, "Nothing runs.")
        let fixture = Fixture()
        defer { fixture.cleanup() }
        try await fixture.start(TaskListResources(tasks: [firstTask], active: activeWorklog))
        let start = try XCTUnwrap(parseTimestamp(activeWorklog.start))
        XCTAssertEqual(fixture.features.tracking.runningEnd, start.addingTimeInterval(30))
    }

    @MainActor
    func testStartingTrackingNotifiesSubmittingThenActiveAndTimerReaders() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        try await fixture.start(TaskListResources(tasks: [firstTask], active: nil))
        XCTAssertNil(fixture.features.tracking.elapsedSeconds)
        let probes = TrackingProbes(fixture.features.tracking)

        fixture.features.tracking.startTracking(taskID: firstTask.id)
        XCTAssertEqual(probes.changed(), ["isSubmitting"])
        try await fixture.client.next().succeed(TaskListResources(tasks: [firstTask], active: activeWorklog))
        // The new worklog runs the selected task, so the sync reloads its history.
        let history = try await fixture.client.next()
        XCTAssertEqual(history.operation, .history(task: firstTask.id, cursor: nil))
        history.succeed(emptyPage)
        try await fixture.settled()
        XCTAssertEqual(probes.changed(), ["active", "isSubmitting", "elapsedSeconds"])
        XCTAssertEqual(fixture.features.tracking.active, activeWorklog)
        XCTAssertFalse(fixture.features.tracking.isSubmitting)
        XCTAssertEqual(fixture.features.tracking.elapsedSeconds, 30)
    }

    @MainActor
    func testRejectedTrackingShowsTheErrorWithTheReloadedDataAndDismissingClearsIt() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        let resources = TaskListResources(tasks: [firstTask], active: nil)
        try await fixture.start(resources)
        let probes = TrackingProbes(fixture.features.tracking)

        fixture.features.tracking.startTracking(taskID: firstTask.id)
        XCTAssertEqual(probes.changed(), ["isSubmitting"])
        try await fixture.client.next().fail(BridgeFailure(message: "Start rejected"))
        let reload = try await fixture.client.next()
        XCTAssertEqual(fixture.features.tracking.recordedError, "Start rejected")
        XCTAssertNil(fixture.features.tracking.error)
        XCTAssertEqual(probes.changed(), [])
        reload.succeed(resources)
        try await fixture.settled()
        XCTAssertEqual(probes.changed(), ["error", "isSubmitting"])
        XCTAssertEqual(fixture.features.tracking.error, "Start rejected")
        fixture.features.tracking.dismissError()
        XCTAssertEqual(probes.changed(), ["error"])
        XCTAssertNil(fixture.features.tracking.error)
    }

    @MainActor
    func testAnAcceptedStartReportsBeforeTheReloadChangesTheRunningWorklog() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        try await fixture.start(TaskListResources(tasks: [firstTask], active: nil))
        let tracking = fixture.features.tracking
        var runningWhenAccepted: [WorklogItem?] = []
        tracking.startTracking(taskID: firstTask.id, accepted: { runningWhenAccepted.append(tracking.active) })
        let start = try await fixture.client.next()
        try await fixture.update("the start and its reload") {
            start.succeed(TaskListResources(tasks: [firstTask], active: activeWorklog))
        } until: {
            tracking.active == activeWorklog
        }
        XCTAssertEqual(runningWhenAccepted, [nil], "Quick Track closes before its rows change.")
    }

    @MainActor
    func testAnErrorWhileTheTrackerWindowIsClosedShowsItsAlertOnceTheWindowOpens() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        try await fixture.start(TaskListResources(tasks: [firstTask], active: nil))
        let tracking = fixture.features.tracking
        tracking.setTrackerWindowOpen(true)
        tracking.setTrackerWindowOpen(false)
        tracking.recordFailure(BridgeFailure(message: "Start rejected"))
        tracking.showRecordedError()
        XCTAssertEqual(tracking.error, "Start rejected", "The menu shows it.")
        XCTAssertFalse(tracking.showsAlert, "An alert would open the window.")
        XCTAssertTrue(fixture.features.presentationGate.canPresent, "An unseen alert blocks no dialog.")
        tracking.setTrackerWindowOpen(true)
        XCTAssertTrue(tracking.showsAlert)
        fixture.features.quickTrack.open()
        fixture.features.quickTrack.close()
        XCTAssertTrue(tracking.showsAlert, "Opening Quick Track leaves an alert that already shows.")
        XCTAssertEqual(tracking.error, "Start rejected")
        tracking.dismissError()
        XCTAssertFalse(tracking.showsAlert)
        XCTAssertNil(tracking.error)
    }

    @MainActor
    func testANewTrackingRequestClearsTheShownErrorWhenItStarts() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        let resources = TaskListResources(tasks: [firstTask], active: nil)
        try await fixture.start(resources)
        fixture.features.tracking.startTracking(taskID: firstTask.id)
        try await fixture.client.next().fail(BridgeFailure(message: "Start rejected"))
        try await fixture.client.next().succeed(resources)
        try await fixture.settled()
        XCTAssertEqual(fixture.features.tracking.error, "Start rejected")

        fixture.features.tracking.startTracking(taskID: firstTask.id)
        XCTAssertNil(fixture.features.tracking.error)
        try await fixture.client.next().fail(BridgeFailure(message: "Start rejected again"))
        try await fixture.client.next().succeed(resources)
        try await fixture.settled()
        XCTAssertEqual(fixture.features.tracking.error, "Start rejected again")
    }

    @MainActor
    func testClockTicksUpdateOnlyElapsedTextWithoutInvalidatingLists() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        fixture.sync.setWindowVisible(true)
        try await fixture.start(TaskListResources(tasks: [firstTask], active: activeWorklog))
        let content = ObservationProbe { ViewReads.content(fixture.features) }
        let controls = ObservationProbe { ViewReads.controls(fixture.features) }
        let timer = ObservationProbe { ViewReads.timer(fixture.features) }
        let display = try XCTUnwrap(fixture.scheduler.display)
        let operationCount = fixture.client.operations.count

        for expected in [31, 32, 33] {
            fixture.advanceClock(by: 1)
            display.fire()
            XCTAssertTrue(timer.consume())
            XCTAssertEqual(fixture.features.tracking.elapsedSeconds, expected)
        }
        XCTAssertFalse(content.consume())
        XCTAssertFalse(controls.consume())
        XCTAssertEqual(fixture.client.operations.count, operationCount)
        display.fire()
        XCTAssertFalse(timer.consume(), "Repeating the same formatted second must not redraw the timer.")
    }

    @MainActor
    func testUnchangedServerPollsDoNotInvalidateControlsOrLists() async throws {
        let fixture = Fixture(saved: serverSettings)
        defer { fixture.cleanup() }
        let resources = TaskListResources(tasks: [firstTask], active: activeWorklog)
        try await fixture.start(resources)
        let content = ObservationProbe { ViewReads.content(fixture.features) }
        let controls = ObservationProbe { ViewReads.controls(fixture.features) }
        let timer = ObservationProbe { ViewReads.timer(fixture.features) }

        for _ in 0..<3 {
            fixture.scheduler.poll?.fire()
            let refresh = try await fixture.client.next()
            XCTAssertTrue(fixture.trackingAvailability.canStop)
            refresh.succeed(resources)
            try await fixture.settled()
            XCTAssertTrue(fixture.trackingAvailability.canStop)
        }
        XCTAssertFalse(content.consume())
        XCTAssertFalse(timer.consume())
        XCTAssertFalse(controls.consume())
    }

    @MainActor
    func testStartingATimerUpdatesTheControls() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        try await fixture.start(TaskListResources(tasks: [firstTask, secondTask, archivedTask], active: nil))
        let controls = ObservationProbe { ViewReads.controls(fixture.features) }

        XCTAssertTrue(fixture.trackingAvailability.canStart(taskID: firstTask.id))
        fixture.features.tracking.startTracking(taskID: firstTask.id)
        XCTAssertFalse(fixture.trackingAvailability.canStart(taskID: firstTask.id))
        let start = try await fixture.client.next()
        start.succeed(TaskListResources(tasks: [firstTask, secondTask, archivedTask], active: activeWorklog))
        try await fixture.client.next().succeed(emptyPage)
        try await fixture.settled()
        XCTAssertEqual(fixture.features.tracking.active, activeWorklog)
        XCTAssertTrue(fixture.trackingAvailability.canStop)
        XCTAssertTrue(controls.consume())
    }
}

/// Reports which tracking properties changed, in declaration order, as views reading each one would see them.
@MainActor
final class TrackingProbes {
    private let probes: [(String, ObservationProbe)]

    init(_ store: TrackingStore) {
        probes = [
            ("active", ObservationProbe { _ = store.active }),
            ("error", ObservationProbe { _ = store.error }),
            ("isSubmitting", ObservationProbe { _ = store.isSubmitting }),
            ("elapsedSeconds", ObservationProbe { _ = store.elapsedSeconds }),
        ]
    }

    func changed() -> [String] { probes.filter { $0.1.consume() }.map(\.0) }
}
