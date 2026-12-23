import Foundation
import XCTest
@testable import TrackerClient

@MainActor
final class ProjectManagementTests: XCTestCase {
    private let globex = ProjectItem(id: "globex", name: "Globex", archived: false)
    private let initech = ProjectItem(id: "initech", name: "Initech", archived: false)
    private let now = "2025-01-01T00:00:00.000Z"

    /// Opens the dialog in a tracker with the projects Globex and Initech.
    private func openDialog(_ fixture: Fixture, tasks: [TaskItem] = []) async throws -> ProjectManagementStore {
        try await fixture.start(TaskListResources(tasks: tasks, projects: [globex, initech], active: nil))
        let store = fixture.features.projectManagement
        store.open()
        XCTAssertTrue(store.isPresented)
        return store
    }

    private func reload(_ projects: [ProjectItem], in fixture: Fixture) async throws {
        let reload = try await fixture.client.next()
        XCTAssertEqual(reload.operation, .refresh(.local))
        try await fixture.update("the reloaded projects") {
            reload.succeed(TaskListResources(tasks: [], projects: projects, active: nil))
        }
    }

    func testTheNumberOfTasksIncludesArchivedOnes() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        let store = try await openDialog(
            fixture,
            tasks: [
                TaskItem(id: "a", name: "Active", archived: false, latestStart: nil, projectId: globex.id),
                TaskItem(id: "b", name: "Archived", archived: true, latestStart: nil, projectId: globex.id),
                TaskItem(id: "c", name: "Free", archived: false, latestStart: nil),
            ])
        XCTAssertEqual(store.taskCount(of: globex), 2)
        XCTAssertEqual(store.taskCount(of: initech), 0)
    }

    func testAnAddedProjectJoinsTheListAndClearsTheField() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        let store = try await openDialog(fixture)
        let umbrella = ProjectItem(id: "umbrella", name: "Umbrella", archived: false)
        XCTAssertFalse(store.canAdd)
        store.setNewName("  ")
        store.add()
        XCTAssertFalse(store.isSubmitting, "A blank name can't be added.")
        store.setNewName("Umbrella")
        XCTAssertTrue(store.canAdd)
        store.add()
        XCTAssertFalse(store.canAdd)
        store.setNewName("Changed")
        store.beginRename(globex)
        store.cancel()
        XCTAssertTrue(store.isPresented, "The dialog stays while it saves.")
        XCTAssertEqual(store.newName, "Umbrella")
        XCTAssertNil(store.renamedProject)
        let request = try await fixture.client.next()
        XCTAssertEqual(request.operation, .createProject(name: "Umbrella", at: now))
        request.saved(project: umbrella)
        try await reload([globex, initech, umbrella], in: fixture)
        XCTAssertEqual(fixture.features.projects.openProjects, [globex, initech, umbrella])
        XCTAssertEqual(store.newName, "")
        XCTAssertNil(store.addError)
        XCTAssertFalse(store.isSubmitting)
        XCTAssertTrue(store.isPresented)
        store.cancel()
        XCTAssertFalse(store.isPresented)
        store.setNewName("Hidden")
        store.beginRename(globex)
        XCTAssertEqual(store.newName, "")
        XCTAssertNil(store.renamedProject)
    }

    func testAProjectThatFailsToSaveKeepsItsNameAndError() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        let store = try await openDialog(fixture)
        store.setNewName("globex")
        store.add()
        let request = try await fixture.client.next()
        request.fail(BridgeFailure(message: "Another project already has this name"))
        try await reload([globex, initech], in: fixture)
        XCTAssertEqual(store.newName, "globex")
        XCTAssertEqual(store.addError, "Another project already has this name")
        XCTAssertNil(store.renameError)
        XCTAssertTrue(store.canAdd)
        store.setNewName("globex")
        XCTAssertNotNil(store.addError, "The error stays until the name changes.")
        store.setNewName("Globex Europe")
        XCTAssertNil(store.addError)

        store.add()
        let retry = try await fixture.client.next()
        retry.fail(BridgeFailure(message: "Timed out", uncertain: true))
        try await reload([globex, initech], in: fixture)
        XCTAssertEqual(
            store.addError, "Could not confirm the change. Check the reloaded data before trying again. Timed out")
        store.cancel()
        store.open()
        XCTAssertEqual(store.newName, "")
        XCTAssertNil(store.addError)
    }

    func testARenameSendsTheNameTheUserSawAndShowsTheNewOne() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        let store = try await openDialog(fixture)
        let europe = ProjectItem(id: globex.id, name: "Zeta", archived: false)
        XCTAssertFalse(store.canSaveRename)
        store.setChangedName("Nothing to rename")
        XCTAssertEqual(store.changedName, "")
        store.beginRename(globex)
        XCTAssertEqual(store.renamedProject, globex)
        XCTAssertEqual(store.changedName, "Globex")
        store.setChangedName(" Globex ")
        XCTAssertFalse(store.canSaveRename, "Only spaces changed.")
        store.setChangedName(" ")
        XCTAssertFalse(store.canSaveRename)
        store.setChangedName("Zeta")
        XCTAssertTrue(store.canSaveRename)
        store.saveRename()
        XCTAssertFalse(store.canSaveRename)
        store.setChangedName("Changed")
        store.cancelRename()
        XCTAssertEqual(store.changedName, "Zeta", "The rename stays while it saves.")
        let request = try await fixture.client.next()
        XCTAssertEqual(
            request.operation, .renameProject(project: globex.id, expectedName: "Globex", name: "Zeta", at: now))
        request.saved(project: europe)
        let reload = try await fixture.client.next()
        XCTAssertEqual(
            fixture.features.projects.projects, [initech, europe], "The new name shows before the reload.")
        try await fixture.update("the reloaded projects") {
            reload.succeed(TaskListResources(tasks: [], projects: [europe, initech], active: nil))
        }
        XCTAssertNil(store.renamedProject)
        XCTAssertNil(store.renameError)
        XCTAssertTrue(store.isPresented)
    }

    func testAFailedRenameKeepsItsDraftAndErrorUntilItIsLeft() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        let store = try await openDialog(fixture)
        store.beginRename(globex)
        store.setChangedName("initech")
        store.saveRename()
        let request = try await fixture.client.next()
        request.fail(BridgeFailure(message: "Another project already has this name"))
        try await reload([globex, initech], in: fixture)
        XCTAssertEqual(store.renamedProject, globex)
        XCTAssertEqual(store.changedName, "initech")
        XCTAssertEqual(store.renameError, "Another project already has this name")
        XCTAssertNil(store.addError)
        XCTAssertEqual(fixture.features.projects.projects, [globex, initech])
        store.setChangedName("Globex Europe")
        XCTAssertNil(store.renameError)
        store.saveRename()
        let retry = try await fixture.client.next()
        retry.fail(BridgeFailure(message: "Project changed in another client", kind: "conflict"))
        try await reload([globex, initech], in: fixture)
        XCTAssertEqual(store.renameError, "Project changed in another client")

        store.beginRename(initech)
        XCTAssertEqual(store.changedName, "Initech")
        XCTAssertNil(store.renameError)
        store.setChangedName("Draft")
        store.cancelRename()
        XCTAssertNil(store.renamedProject)
        XCTAssertEqual(store.changedName, "")
        store.beginRename(initech)
        store.cancel()
        store.open()
        XCTAssertNil(store.renamedProject, "A reopened dialog renames nothing.")
    }
}
