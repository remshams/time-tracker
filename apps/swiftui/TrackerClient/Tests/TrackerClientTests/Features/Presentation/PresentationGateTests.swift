import Foundation
import XCTest
@testable import TrackerClient

@MainActor
extension PresentationGate {
    /// Builds a gate whose connection is never confirmed, so no dialog can open. The other suites and
    /// `Support/TestSupport.swift` use it too.
    convenience init() {
        self.init(connection: ConnectionStore(settings: .local))
    }
}

@MainActor
final class PresentationGateTests: XCTestCase {
    private struct Dialog {
        let name: String
        let isPresented: () -> Bool
        let open: () -> Void
        let cancel: () -> Void
    }

    private let resources = TaskListResources(tasks: [firstTask, secondTask, archivedTask], active: nil)

    func testADialogCanOpenOnlyWhileTheConnectionIsConfirmedAndNothingShows() async {
        let connection = ConnectionStore(settings: .local)
        let gate = PresentationGate(connection: connection)
        let sheet = NSObject()
        let alert = NSObject()
        XCTAssertFalse(gate.canPresent, "A dialog can open before the connection is confirmed.")

        connection.acceptTaskList()
        XCTAssertTrue(gate.canPresent)

        gate.update(sheet, isShown: true)
        gate.update(alert, kind: .alert, isShown: true)
        XCTAssertFalse(gate.canPresent)
        XCTAssertTrue(gate.showsSheet)

        gate.update(sheet, isShown: false)
        XCTAssertFalse(gate.canPresent, "The alert's claim ended with the sheet's.")
        XCTAssertFalse(gate.showsSheet)

        gate.update(alert, kind: .alert, isShown: false)
        XCTAssertTrue(gate.canPresent)
        XCTAssertFalse(gate.showsSheet)
    }

    func testAnUnchangedClaimDoesNotNotifyObservers() async {
        let connection = ConnectionStore(settings: .local)
        connection.acceptTaskList()
        let gate = PresentationGate(connection: connection)
        let holder = NSObject()
        let probe = ObservationProbe { _ = gate.canPresent }

        gate.update(holder, isShown: false)
        XCTAssertFalse(probe.consume())
        gate.update(holder, isShown: true)
        XCTAssertTrue(probe.consume())
        gate.update(holder, isShown: true)
        XCTAssertFalse(probe.consume())
    }

    func testAvailabilityNotifiesOnlyWhenItChanges() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        let gate = fixture.features.presentationGate
        let probe = ObservationProbe { _ = gate.canPresent }
        XCTAssertFalse(gate.canPresent)
        try await fixture.start(TaskListResources(tasks: [firstTask], active: nil))
        XCTAssertTrue(probe.consume())
        XCTAssertTrue(gate.canPresent)
        fixture.taskCreation.open()
        XCTAssertTrue(probe.consume())
        XCTAssertFalse(gate.canPresent)
        fixture.taskCreation.setName("Draft")
        XCTAssertFalse(probe.consume())
        fixture.taskCreation.cancel()
        XCTAssertTrue(probe.consume())
        XCTAssertTrue(gate.canPresent)
    }

    func testEveryDialogStaysClosedWhileTheConnectionIsUnconfirmed() async {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        for dialog in dialogs(fixture) {
            dialog.open()
            XCTAssertFalse(dialog.isPresented(), "\(dialog.name) opened without a confirmed connection.")
        }
    }

    func testAnOpenDialogBlocksEveryDialogUntilItCloses() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        try await start(fixture)
        let dialogs = dialogs(fixture)
        let gate = fixture.features.presentationGate

        for dialog in dialogs {
            dialog.open()
            XCTAssertTrue(dialog.isPresented(), "\(dialog.name) didn't open.")
            XCTAssertTrue(gate.showsSheet, "\(dialog.name) didn't claim the gate.")
            XCTAssertFalse(gate.canPresent)
            for other in dialogs where other.name != dialog.name {
                other.open()
                XCTAssertFalse(other.isPresented(), "\(other.name) opened while \(dialog.name) shows.")
            }
            XCTAssertFalse(
                fixture.taskArchiving.canUnarchive(taskID: archivedTask.id),
                "Unarchiving shows no dialog, but it is blocked while \(dialog.name) shows.")
            dialog.cancel()
            XCTAssertTrue(gate.canPresent, "The gate stays claimed after \(dialog.name) closed.")
        }
    }

    func testTheTrackingErrorBlocksEveryDialogUntilItIsDismissed() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        try await start(fixture)
        let dialogs = dialogs(fixture)
        let gate = fixture.features.presentationGate

        fixture.features.tracking.setTrackerWindowOpen(true)
        fixture.features.tracking.recordFailure(BridgeFailure(message: "Start rejected"))
        fixture.features.tracking.showRecordedError()
        XCTAssertFalse(gate.canPresent)
        XCTAssertFalse(gate.showsSheet)
        for dialog in dialogs {
            dialog.open()
            XCTAssertFalse(dialog.isPresented(), "\(dialog.name) opened while the tracking error shows.")
        }

        fixture.features.tracking.dismissError()
        XCTAssertTrue(gate.canPresent)
        for dialog in dialogs {
            dialog.open()
            XCTAssertTrue(dialog.isPresented(), "\(dialog.name) stays blocked after the tracking error closed.")
            dialog.cancel()
        }
    }

    /// Loads the tasks and a completed worklog of the selected task, so every dialog can open.
    private func start(_ fixture: Fixture) async throws {
        try await fixture.start(resources)
        fixture.features.worklogHistory.reload()
        let page = try await fixture.client.next()
        page.succeed(HistoryPage(worklogs: [oldWorklog], nextCursor: nil, reset: false))
        try await fixture.settled()
        XCTAssertEqual(fixture.features.worklogHistory.worklogs, [oldWorklog])
        XCTAssertEqual(fixture.features.taskCatalog.selectedTask, firstTask)
    }

    private func dialogs(_ fixture: Fixture) -> [Dialog] {
        let features = fixture.features
        return [
            Dialog(
                name: "Task creation", isPresented: { features.taskCreation.isPresented },
                open: { features.taskCreation.open() }, cancel: { features.taskCreation.cancel() }),
            Dialog(
                name: "Task rename", isPresented: { features.taskRename.isPresented },
                open: { features.taskRename.open(task: firstTask) }, cancel: { features.taskRename.cancel() }),
            Dialog(
                name: "Task archive", isPresented: { features.taskArchiving.isPresented },
                open: { features.taskArchiving.openArchive(task: firstTask) },
                cancel: { features.taskArchiving.cancel() }),
            Dialog(
                name: "New project", isPresented: { features.taskMove.isPresented },
                open: { features.taskMove.openNewProject(for: [firstTask]) }, cancel: { features.taskMove.cancel() }),
            Dialog(
                name: "Projects", isPresented: { features.projectManagement.isPresented },
                open: { features.projectManagement.open() }, cancel: { features.projectManagement.cancel() }),
            Dialog(
                name: "Bulk archive", isPresented: { features.bulkTaskArchiving.isPresented },
                open: { features.bulkTaskArchiving.open() }, cancel: { features.bulkTaskArchiving.cancel() }),
            Dialog(
                name: "Worklog correction", isPresented: { features.worklogCorrection.isPresented },
                open: { features.worklogCorrection.open(worklog: oldWorklog) },
                cancel: { features.worklogCorrection.cancel() }),
            Dialog(
                name: "Worklog move", isPresented: { features.worklogMove.isPresented },
                open: { features.worklogMove.open(worklog: oldWorklog) },
                cancel: { features.worklogMove.cancel() }),
            Dialog(
                name: "Worklog split", isPresented: { features.worklogSplit.isPresented },
                open: { features.worklogSplit.open(worklog: oldWorklog) },
                cancel: { features.worklogSplit.cancel() }),
            Dialog(
                name: "Worklog deletion", isPresented: { features.worklogDeletion.isPresented },
                open: { features.worklogDeletion.open(worklog: oldWorklog) },
                cancel: { features.worklogDeletion.cancel() }),
        ]
    }
}
