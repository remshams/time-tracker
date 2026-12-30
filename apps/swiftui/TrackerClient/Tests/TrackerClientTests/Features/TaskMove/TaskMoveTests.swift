import Foundation
import XCTest
@testable import TrackerClient

@MainActor
final class TaskMoveTests: XCTestCase {
    private let globex = ProjectItem(id: "globex", name: "Globex", archived: false)
    private let initech = ProjectItem(id: "initech", name: "Initech", archived: false)
    private let task = TaskItem(id: "t", name: "Review", archived: false, latestStart: nil, projectId: "globex")
    private let now = "2025-01-01T00:00:00.000Z"

    private func moved(to projectID: String?) -> TaskItem {
        TaskItem(id: "t", name: "Review", archived: false, latestStart: nil, projectId: projectID)
    }

    private func start(_ fixture: Fixture) async throws -> TaskMoveStore {
        try await fixture.start(TaskListResources(tasks: [task], projects: [globex, initech], active: nil))
        return fixture.features.taskMove
    }

    /// Answers the reload after a save with `tasks` and `projects`.
    private func reload(_ tasks: [TaskItem], _ projects: [ProjectItem], in fixture: Fixture) async throws {
        let reload = try await fixture.client.next()
        XCTAssertEqual(reload.operation, .refresh(.local))
        try await fixture.update("the reloaded task list") {
            reload.succeed(TaskListResources(tasks: tasks, projects: projects, active: nil))
        }
    }

    func testAMoveSendsTheProjectTheUserSawAndShowsTheReloadedOne() async throws {
        for (from, to) in [("globex", "initech"), ("globex", nil), (nil, "globex")] as [(String?, String?)] {
            let fixture = Fixture()
            defer { fixture.cleanup() }
            let store = try await start(fixture)
            store.move([moved(to: from)], to: to)
            XCTAssertFalse(store.canMove, "One move runs at a time.")
            store.move([task], to: "initech")
            store.openNewProject(for: [task])
            XCTAssertFalse(store.isPresented)
            let request = try await fixture.client.next()
            XCTAssertEqual(request.operation, .moveTask(task: "t", expectedProject: from, project: to, at: now))
            request.saved(task: moved(to: to))
            try await reload([moved(to: to)], [globex, initech], in: fixture)
            XCTAssertEqual(fixture.features.taskCatalog.tasks, [moved(to: to)])
            XCTAssertTrue(store.canMove)
            XCTAssertNil(store.moveError)
        }
    }

    func testAnArchivedTaskMovesOutOfAnArchivedProject() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        let old = ProjectItem(id: "old", name: "Old", archived: true)
        func archivedTask(in projectID: String) -> TaskItem {
            TaskItem(id: "t", name: "Review", archived: true, latestStart: nil, projectId: projectID)
        }
        try await fixture.start(
            TaskListResources(tasks: [archivedTask(in: old.id)], projects: [globex, old], active: nil))
        fixture.features.taskMove.move([archivedTask(in: old.id)], to: globex.id)
        let request = try await fixture.client.next()
        XCTAssertEqual(
            request.operation, .moveTask(task: "t", expectedProject: old.id, project: globex.id, at: now))
        request.saved(task: archivedTask(in: globex.id))
        try await reload([archivedTask(in: globex.id)], [globex, old], in: fixture)
        XCTAssertNil(fixture.features.taskMove.moveError)
        XCTAssertEqual(fixture.features.taskCatalog.tasks, [archivedTask(in: globex.id)])
    }

    func testChoosingTheTasksOwnProjectSendsNothing() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        let store = try await start(fixture)
        let sent = fixture.client.operations.count
        store.move([task], to: globex.id)
        XCTAssertTrue(store.canMove)
        try await fixture.settled()
        XCTAssertEqual(fixture.client.operations.count, sent)
    }

    func testAFailedMoveShowsItsErrorOverTheReloadedListUntilItIsDismissed() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        let store = try await start(fixture)
        let gate = fixture.features.presentationGate
        store.move([task], to: initech.id)
        let request = try await fixture.client.next()
        request.fail(BridgeFailure(message: "Task changed in the meantime", kind: "conflict"))
        let reload = try await fixture.client.next()
        XCTAssertNil(store.moveError, "The error waits for the reload.")
        try await fixture.update("the reload after the failure") {
            reload.succeed(TaskListResources(tasks: [moved(to: nil)], projects: [globex, initech], active: nil))
        }
        XCTAssertEqual(store.moveError, "Task changed in the meantime")
        XCTAssertEqual(fixture.features.taskCatalog.tasks, [moved(to: nil)])
        XCTAssertFalse(gate.canPresent)
        XCTAssertFalse(gate.showsSheet, "An alert doesn't reveal the window.")
        store.move([moved(to: nil)], to: initech.id)
        store.dismissMoveError()
        XCTAssertNil(store.moveError)
        XCTAssertTrue(gate.canPresent)
        XCTAssertEqual(fixture.client.operations.last, .refresh(.local), "Nothing moves while the alert shows.")
    }

    func testAnUncertainMoveAsksToCheckTheReloadedData() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        let store = try await start(fixture)
        store.move([task], to: nil)
        let request = try await fixture.client.next()
        request.fail(BridgeFailure(message: "Timed out", kind: "unavailable", uncertain: true))
        try await reload([task], [globex, initech], in: fixture)
        XCTAssertEqual(
            store.moveError,
            "Could not confirm the change. Check the reloaded data before trying again. Timed out")
    }

    func testANewProjectIsSavedBeforeTheTaskMovesToIt() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        let store = try await start(fixture)
        let umbrella = ProjectItem(id: "umbrella", name: "Umbrella", archived: false)
        store.openNewProject(for: [task])
        XCTAssertTrue(store.isPresented)
        XCTAssertTrue(fixture.features.presentationGate.showsSheet)
        XCTAssertEqual(store.tasks, [task])
        XCTAssertFalse(store.canSubmit)
        store.setNewProjectName(" \n ")
        XCTAssertFalse(store.canSubmit, "A blank project name can't be created.")
        store.setNewProjectName("Umbrella")
        XCTAssertTrue(store.canSubmit)
        fixture.features.taskGroups.show(only: ProjectFilter(projectID: globex.id))
        store.submit()
        XCTAssertFalse(store.canSubmit)
        store.setNewProjectName("Changed")
        store.cancel()
        XCTAssertTrue(store.isPresented, "The dialog stays while it saves.")
        XCTAssertEqual(store.newProjectName, "Umbrella")
        let creation = try await fixture.client.next()
        XCTAssertEqual(creation.operation, .createProject(name: "Umbrella", at: now))
        creation.saved(project: umbrella)
        let move = try await fixture.client.next()
        XCTAssertEqual(
            move.operation, .moveTask(task: "t", expectedProject: globex.id, project: umbrella.id, at: now))
        move.saved(task: moved(to: umbrella.id))
        try await reload([moved(to: umbrella.id)], [globex, initech, umbrella], in: fixture)
        XCTAssertFalse(store.isPresented)
        XCTAssertFalse(store.isSubmitting)
        XCTAssertNil(store.error)
        XCTAssertEqual(fixture.features.projects.project(of: moved(to: umbrella.id)), umbrella)
        XCTAssertNil(fixture.features.taskGroups.filter, "The moved task leaves the filtered project.")

        store.openNewProject(for: [moved(to: umbrella.id)])
        XCTAssertEqual(store.newProjectName, "")
        XCTAssertNil(store.createdProject)
    }

    func testARefusedProjectKeepsTheDialogAndMovesNothing() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        let store = try await start(fixture)
        store.openNewProject(for: [task])
        store.setNewProjectName("initech")
        store.submit()
        let creation = try await fixture.client.next()
        creation.fail(BridgeFailure(message: "Another project already has this name"))
        try await reload([task], [globex, initech], in: fixture)
        XCTAssertTrue(store.isPresented)
        XCTAssertNil(store.createdProject)
        XCTAssertEqual(store.error, "Another project already has this name")
        XCTAssertEqual(store.newProjectName, "initech")
        XCTAssertTrue(store.canSubmit)
        store.setNewProjectName("Umbrella")
        XCTAssertNil(store.error)
        store.cancel()
        XCTAssertFalse(store.isPresented)
        store.setNewProjectName("Hidden")
        XCTAssertEqual(store.newProjectName, "Umbrella", "A closed dialog keeps its content.")
    }

    func testAMoveThatFailsAfterItsNewProjectRepeatsOnlyTheMove() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        let store = try await start(fixture)
        let umbrella = ProjectItem(id: "umbrella", name: "Umbrella", archived: false)
        store.openNewProject(for: [task])
        store.setNewProjectName("Umbrella")
        store.submit()
        let creation = try await fixture.client.next()
        creation.saved(project: umbrella)
        let move = try await fixture.client.next()
        move.fail(BridgeFailure(message: "Server offline", kind: "unavailable"))
        try await reload([task], [globex, initech, umbrella], in: fixture)
        XCTAssertTrue(store.isPresented)
        XCTAssertEqual(store.createdProject, umbrella)
        XCTAssertEqual(
            store.error, #"The project "Umbrella" was created, but the task wasn't moved. Server offline"#)
        store.setNewProjectName("Another name")
        XCTAssertEqual(store.newProjectName, "Umbrella", "The project already has its name.")

        store.submit()
        XCTAssertNil(store.error)
        let retry = try await fixture.client.next()
        XCTAssertEqual(
            retry.operation, .moveTask(task: "t", expectedProject: globex.id, project: umbrella.id, at: now))
        retry.fail(BridgeFailure(message: "Timed out", kind: "unavailable", uncertain: true))
        try await reload([moved(to: umbrella.id)], [globex, initech, umbrella], in: fixture)
        XCTAssertEqual(
            store.error,
            #"The project "Umbrella" was created. "#
                + "Could not confirm the change. Check the reloaded data before trying again. Timed out")

        store.submit()
        XCTAssertFalse(store.isPresented, "The reloaded task shows that the move succeeded.")
        XCTAssertEqual(fixture.client.operations.last, .refresh(.local), "The move isn't sent again.")
    }

    private func several(movedTo projectIDs: [String?]) -> [TaskItem] {
        zip(["a", "b", "c"], projectIDs).map { id, projectID in
            TaskItem(id: id, name: "Task \(id)", archived: false, latestStart: nil, projectId: projectID)
        }
    }

    /// Answers one move after the other and returns the moved tasks' IDs.
    private func answerMoves(_ count: Int, in fixture: Fixture) async throws -> [String] {
        var taskIDs: [String] = []
        for _ in 0..<count {
            let request = try await fixture.client.next()
            guard case .moveTask(let taskID, _, _, _) = request.operation else {
                XCTFail("Unexpected request: \(request.operation)")
                return taskIDs
            }
            taskIDs.append(taskID)
            request.saved(task: task)
        }
        return taskIDs
    }

    func testSeveralTasksMoveOneAfterTheOtherAndStaySelected() async throws {
        let collapsed = MemoryCollapsedGroups([globex.id, initech.id])
        let fixture = Fixture(collapsedGroups: collapsed)
        defer { fixture.cleanup() }
        let before = several(movedTo: [globex.id, initech.id, globex.id])
        try await fixture.start(TaskListResources(tasks: before, projects: [globex, initech], active: nil))
        let features = fixture.features
        // The filter shows the tasks of a project that is collapsed without it.
        features.taskGroups.show(only: ProjectFilter(projectID: globex.id))
        features.navigation.select(["a", "c"])
        features.taskMove.move(features.navigation.tasksForAction(on: before[2]) + [before[1]], to: initech.id)
        let moved = try await answerMoves(2, in: fixture)
        XCTAssertEqual(moved, ["a", "c"], "A task that is there already needs no request.")
        let after = several(movedTo: [initech.id, initech.id, initech.id])
        try await reload(after, [globex, initech], in: fixture)
        XCTAssertNil(features.taskMove.moveError)
        XCTAssertNil(features.taskGroups.filter)
        XCTAssertEqual(collapsed.saved, [globex.id], "The new project shows the tasks.")
        XCTAssertEqual(features.navigation.selectedTaskIDs, ["a", "c"])
    }

    func testATaskThatMovedIsNotSentAgainWhenTheReloadFails() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        let tasks = several(movedTo: [globex.id, globex.id, globex.id])
        try await fixture.start(TaskListResources(tasks: tasks, projects: [globex, initech], active: nil))
        let features = fixture.features
        features.navigation.select(["a", "b", "c"])
        features.taskMove.move(tasks, to: initech.id)
        _ = try await answerMoves(1, in: fixture)
        for description in ["the refused move", "the failed reload"] {
            let request = try await fixture.client.next()
            try await fixture.update(description) {
                request.fail(BridgeFailure(message: "Server offline", kind: "unavailable"))
            }
        }
        features.taskMove.dismissMoveError()
        features.taskMove.move(features.navigation.tasksForAction(on: tasks[1]), to: initech.id)
        let retried = try await answerMoves(2, in: fixture)
        XCTAssertEqual(retried, ["b", "c"])
    }

    func testTheFirstFailureStopsTheMovesAndTheNextTryMovesTheRest() async throws {
        let collapsed = MemoryCollapsedGroups([globex.id])
        let fixture = Fixture(collapsedGroups: collapsed)
        defer { fixture.cleanup() }
        let before = several(movedTo: [globex.id, globex.id, globex.id])
        try await fixture.start(TaskListResources(tasks: before, projects: [globex, initech], active: nil))
        let features = fixture.features
        features.taskGroups.show(only: ProjectFilter(projectID: globex.id))
        features.navigation.select(["a", "b", "c"])
        features.taskMove.move(before, to: initech.id)
        _ = try await answerMoves(1, in: fixture)
        let refused = try await fixture.client.next()
        refused.fail(BridgeFailure(message: "Task changed in the meantime", kind: "conflict"))
        let after = several(movedTo: [initech.id, globex.id, globex.id])
        try await reload(after, [globex, initech], in: fixture)
        XCTAssertEqual(features.taskMove.moveError, "1 of 3 tasks moved. \"Task b\": Task changed in the meantime")
        XCTAssertEqual(features.navigation.selectedTaskIDs, ["a", "b", "c"])
        XCTAssertEqual(collapsed.saved, [], "The tasks that didn't move show too.")

        features.taskMove.dismissMoveError()
        features.taskMove.move(features.navigation.tasksForAction(on: after[1]), to: initech.id)
        let retried = try await answerMoves(2, in: fixture)
        XCTAssertEqual(retried, ["b", "c"])
        try await reload(several(movedTo: [initech.id, initech.id, initech.id]), [globex, initech], in: fixture)
        XCTAssertNil(features.taskMove.moveError)
    }

    func testSeveralTasksMoveToANewProjectAndTheNextTryMovesTheRest() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        let umbrella = ProjectItem(id: "umbrella", name: "Umbrella", archived: false)
        let before = several(movedTo: [globex.id, nil, initech.id])
        try await fixture.start(TaskListResources(tasks: before, projects: [globex, initech], active: nil))
        let store = fixture.features.taskMove
        store.openNewProject(for: before)
        store.setNewProjectName("Umbrella")
        store.submit()
        let creation = try await fixture.client.next()
        creation.saved(project: umbrella)
        _ = try await answerMoves(1, in: fixture)
        let refused = try await fixture.client.next()
        refused.fail(BridgeFailure(message: "Server offline", kind: "unavailable"))
        try await reload(
            several(movedTo: [umbrella.id, nil, initech.id]), [globex, initech, umbrella], in: fixture)
        XCTAssertTrue(store.isPresented)
        XCTAssertEqual(
            store.error, #"The project "Umbrella" was created. 1 of 3 tasks moved. "Task b": Server offline"#)

        store.submit()
        _ = try await answerMoves(1, in: fixture)
        let refusedAgain = try await fixture.client.next()
        refusedAgain.fail(BridgeFailure(message: "Server offline", kind: "unavailable"))
        try await reload(
            several(movedTo: [umbrella.id, umbrella.id, initech.id]), [globex, initech, umbrella], in: fixture)
        XCTAssertEqual(
            store.error, #"The project "Umbrella" was created. 2 of 3 tasks moved. "Task c": Server offline"#,
            "The count includes the earlier tries.")

        store.submit()
        let last = try await answerMoves(1, in: fixture)
        XCTAssertEqual(last, ["c"])
        try await reload(
            several(movedTo: [umbrella.id, umbrella.id, umbrella.id]), [globex, initech, umbrella], in: fixture)
        XCTAssertFalse(store.isPresented)
    }

    func testMovingAnotherTaskDeselectsTheOnesThatTheFilterThenHides() async throws {
        let fixture = Fixture(collapsedGroups: MemoryCollapsedGroups([globex.id]))
        defer { fixture.cleanup() }
        let before = several(movedTo: [globex.id, globex.id, globex.id])
        try await fixture.start(TaskListResources(tasks: before, projects: [globex, initech], active: nil))
        let features = fixture.features
        features.taskGroups.show(only: ProjectFilter(projectID: globex.id))
        features.navigation.select(["a", "b"])
        features.taskMove.move(features.navigation.tasksForAction(on: before[2]), to: initech.id)
        let moved = try await answerMoves(1, in: fixture)
        XCTAssertEqual(moved, ["c"])
        let reload = try await fixture.client.next()
        reload.succeed(
            TaskListResources(
                tasks: several(movedTo: [globex.id, globex.id, initech.id]), projects: [globex, initech], active: nil))
        try await fixture.settledAfterHistoryReload()
        XCTAssertEqual(features.navigation.shownTaskID, "a", "One hidden task may stay open, but not two.")
    }
}
