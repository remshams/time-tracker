import Foundation
import XCTest
@testable import TrackerClient

/// The project field of the New task dialog.
@MainActor
final class TaskCreationProjectTests: XCTestCase {
    private let globex = ProjectItem(id: "globex", name: "Globex", archived: false)
    private let initech = ProjectItem(id: "initech", name: "Initech", archived: false)
    private let now = "2025-01-01T00:00:00.000Z"
    private let later = "2025-01-01T00:00:30.000Z"

    /// Opens the dialog with "Planning" as the task name, in a tracker that has the project Globex.
    private func openDialog(_ fixture: Fixture) async throws {
        try await fixture.start(TaskListResources(tasks: [], projects: [globex], active: nil))
        fixture.taskCreation.open()
        fixture.taskCreation.setName("Planning")
    }

    /// Fails `request` and answers the reload after it with `projects`.
    private func fail(
        _ request: FakeClient.Request, _ failure: BridgeFailure, projects: [ProjectItem], in fixture: Fixture
    ) async throws {
        request.fail(failure)
        let reload = try await fixture.client.next()
        XCTAssertEqual(reload.operation, .refresh(.local))
        try await fixture.update("the reload after the failure") {
            reload.succeed(TaskListResources(tasks: [], projects: projects, active: nil))
        }
    }

    func testAChosenProjectGoesOutWithTheTask() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        try await openDialog(fixture)
        XCTAssertEqual(fixture.taskCreation.project, .none)
        fixture.taskCreation.setProject(.existing(globex.id))
        fixture.taskCreation.submit()
        let creation = try await fixture.client.next()
        XCTAssertEqual(creation.operation, .create(name: "Planning", project: globex.id, at: now))
        let created = TaskItem(id: "t", name: "Planning", archived: false, latestStart: nil, projectId: globex.id)
        creation.created(
            taskID: created.id, resources: TaskListResources(tasks: [created], projects: [globex], active: nil))
        let history = try await fixture.client.next()
        history.succeed(emptyPage)
        try await fixture.settled()
        XCTAssertFalse(fixture.taskCreation.isPresented)
        XCTAssertEqual(fixture.features.navigation.shownTask, created)

        fixture.taskCreation.open()
        XCTAssertEqual(fixture.taskCreation.project, .none, "Each new dialog starts without a project.")
    }

    func testANewProjectIsSavedBeforeTheTask() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        try await openDialog(fixture)
        fixture.taskCreation.setProject(.new)
        XCTAssertFalse(fixture.taskCreation.canSubmit)
        fixture.taskCreation.setNewProjectName(" \n ")
        XCTAssertFalse(fixture.taskCreation.canSubmit, "A blank project name can't be created.")
        fixture.taskCreation.setNewProjectName("Initech")
        XCTAssertTrue(fixture.taskCreation.canSubmit)
        fixture.taskCreation.submit()
        let project = try await fixture.client.next()
        XCTAssertEqual(project.operation, .createProject(name: "Initech", at: now))
        fixture.taskCreation.setProject(.none)
        fixture.taskCreation.setNewProjectName("Changed")
        XCTAssertEqual(fixture.taskCreation.project, .new, "The dialog doesn't change while it saves.")
        XCTAssertEqual(fixture.taskCreation.newProjectName, "Initech")
        project.saved(project: initech)
        let creation = try await fixture.client.next()
        XCTAssertEqual(creation.operation, .create(name: "Planning", project: initech.id, at: now))
        XCTAssertTrue(fixture.taskCreation.isSubmitting)
        let created = TaskItem(id: "t", name: "Planning", archived: false, latestStart: nil, projectId: initech.id)
        creation.created(
            taskID: created.id,
            resources: TaskListResources(tasks: [created], projects: [globex, initech], active: nil))
        let history = try await fixture.client.next()
        history.succeed(emptyPage)
        try await fixture.settled()
        XCTAssertFalse(fixture.taskCreation.isPresented)
        XCTAssertEqual(fixture.features.projects.project(of: created), initech)

        fixture.taskCreation.open()
        XCTAssertEqual(fixture.taskCreation.newProjectName, "")
    }

    func testATaskThatFailsAfterItsNewProjectSelectsTheProjectForTheNextTry() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        try await openDialog(fixture)
        fixture.taskCreation.setProject(.new)
        fixture.taskCreation.setNewProjectName("Initech")
        fixture.taskCreation.submit()
        let project = try await fixture.client.next()
        project.saved(project: initech)
        let creation = try await fixture.client.next()
        creation.fail(BridgeFailure(message: "Server offline", kind: "unavailable"))
        let reload = try await fixture.client.next()
        try await fixture.update("the failed reload") {
            reload.fail(BridgeFailure(message: "Server offline", kind: "unavailable"))
        } until: {
            fixture.features.connection.stale
        }
        XCTAssertTrue(fixture.taskCreation.isPresented)
        XCTAssertEqual(
            fixture.taskCreation.error,
            #"The project "Initech" was created, but the task wasn't. Server offline"#)
        XCTAssertEqual(fixture.taskCreation.refusedField, .name, "The project's field, which had the focus, is gone.")
        XCTAssertEqual(fixture.taskCreation.name, "Planning")
        XCTAssertEqual(fixture.taskCreation.project, .existing(initech.id))
        XCTAssertEqual(fixture.taskCreation.newProjectName, "")
        XCTAssertEqual(
            fixture.features.projects.openProjects, [globex, initech],
            "The dialog can show the new project although the reload failed.")

        fixture.clock.now.addTimeInterval(30)
        fixture.taskCreation.submit()
        let retry = try await fixture.client.next()
        XCTAssertEqual(retry.operation, .create(name: "Planning", project: initech.id, at: later))
        try await fail(retry, BridgeFailure(message: "Rejected"), projects: [globex, initech], in: fixture)
        XCTAssertEqual(fixture.taskCreation.error, "Rejected", "Only the first try created the project.")
        XCTAssertNil(fixture.taskCreation.refusedField, "The chosen project can be the reason too.")
    }

    func testAnUnconfirmedTaskAfterItsNewProjectIsNotReportedAsMissing() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        try await openDialog(fixture)
        fixture.taskCreation.setProject(.new)
        fixture.taskCreation.setNewProjectName("Initech")
        fixture.taskCreation.submit()
        let project = try await fixture.client.next()
        project.saved(project: initech)
        let creation = try await fixture.client.next()
        try await fail(
            creation, BridgeFailure(message: "Response lost", kind: "unavailable", uncertain: true),
            projects: [globex, initech], in: fixture)
        XCTAssertEqual(
            fixture.taskCreation.error,
            #"The project "Initech" was created. Could not confirm the change. "#
                + "Check the reloaded data before trying again. Response lost")
    }

    func testARefusedProjectNameKeepsTheDraftAndCreatesNoTask() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        try await openDialog(fixture)
        fixture.taskCreation.setProject(.new)
        fixture.taskCreation.setNewProjectName("globex")
        fixture.taskCreation.submit()
        let taken = "Another project already has this name"
        let first = try await fixture.client.next()
        try await fail(first, BridgeFailure(message: taken), projects: [globex], in: fixture)
        XCTAssertEqual(fixture.taskCreation.error, taken)
        XCTAssertEqual(fixture.taskCreation.refusedField, .newProjectName)
        XCTAssertEqual(fixture.taskCreation.name, "Planning")
        XCTAssertEqual(fixture.taskCreation.project, .new)
        XCTAssertEqual(fixture.taskCreation.newProjectName, "globex")
        XCTAssertTrue(fixture.taskCreation.canSubmit)

        fixture.taskCreation.setNewProjectName("globex")
        XCTAssertEqual(fixture.taskCreation.error, taken, "An unchanged name keeps the message.")
        fixture.taskCreation.setNewProjectName("Globex 2")
        XCTAssertNil(fixture.taskCreation.error)
        XCTAssertNil(fixture.taskCreation.refusedField)
        fixture.taskCreation.submit()
        let second = try await fixture.client.next()
        try await fail(second, BridgeFailure(message: taken), projects: [globex], in: fixture)
        fixture.taskCreation.setProject(.new)
        XCTAssertEqual(fixture.taskCreation.error, taken)
        fixture.taskCreation.setProject(.existing(globex.id))
        XCTAssertNil(fixture.taskCreation.error, "Another choice clears the message.")
        XCTAssertFalse(
            fixture.client.operations.contains {
                if case .create = $0 { return true }; return false
            })
    }

    func testAnUnconfirmedProjectCreatesNoTaskAndShowsWhenTheReloadFindsIt() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        try await openDialog(fixture)
        fixture.taskCreation.setProject(.new)
        fixture.taskCreation.setNewProjectName("Initech")
        fixture.taskCreation.submit()
        let project = try await fixture.client.next()
        try await fail(
            project, BridgeFailure(message: "Response lost", kind: "unavailable", uncertain: true),
            projects: [globex, initech], in: fixture)
        XCTAssertEqual(
            fixture.taskCreation.error,
            "Could not confirm the change. Check the reloaded data before trying again. Response lost")
        XCTAssertNil(fixture.taskCreation.refusedField, "An outage doesn't refuse the name.")
        XCTAssertEqual(fixture.taskCreation.project, .new)
        XCTAssertEqual(fixture.features.projects.openProjects, [globex, initech])
        XCTAssertFalse(
            fixture.client.operations.contains {
                if case .create = $0 { return true }; return false
            })
    }

    func testAClosedDialogIgnoresTheProjectField() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        try await fixture.start(TaskListResources(tasks: [], projects: [globex], active: nil))
        fixture.taskCreation.setProject(.new)
        fixture.taskCreation.setNewProjectName("Initech")
        XCTAssertEqual(fixture.taskCreation.project, .none)
        XCTAssertEqual(fixture.taskCreation.newProjectName, "")
    }

    /// Opens the dialog with each filter in a tracker with `projects`, and returns the projects it chooses.
    private func chosenProjects(
        default id: String?, projects: [ProjectItem], filters: [ProjectFilter?]
    ) async throws -> [TaskCreationProject] {
        let fixture = Fixture(defaultProject: MemoryDefaultProject(id))
        defer { fixture.cleanup() }
        try await fixture.start(TaskListResources(tasks: [], projects: projects, active: nil))
        return filters.map { filter in
            fixture.features.taskGroups.show(only: filter)
            fixture.taskCreation.open()
            defer { fixture.taskCreation.cancel() }
            return fixture.taskCreation.project
        }
    }

    func testTheDialogOpensWithTheFilteredProjectOrElseTheDefault() async throws {
        let filters = [nil, ProjectFilter(projectID: initech.id), ProjectFilter(projectID: nil)]
        let withDefault = try await chosenProjects(default: globex.id, projects: [globex, initech], filters: filters)
        XCTAssertEqual(withDefault, [.existing(globex.id), .existing(initech.id), .none])
        let withoutDefault = try await chosenProjects(default: nil, projects: [globex, initech], filters: filters)
        XCTAssertEqual(withoutDefault, [.none, .existing(initech.id), .none])
    }

    func testAMissingOrArchivedProjectIsNotChosen() async throws {
        let archived = ProjectItem(id: globex.id, name: globex.name, archived: true)
        let filters = [nil, ProjectFilter(projectID: globex.id)]
        for projects in [[initech], [initech, archived]] {
            let chosen = try await chosenProjects(default: globex.id, projects: projects, filters: filters)
            XCTAssertEqual(chosen, [.none, .none])
        }
        let filtered = try await chosenProjects(
            default: initech.id, projects: [initech, archived], filters: [ProjectFilter(projectID: globex.id)])
        XCTAssertEqual(filtered, [.none], "The default doesn't replace the filtered project.")
    }

    func testAProjectHeadingChoosesItsProjectInsteadOfTheDefaultAndTheFilter() async throws {
        let fixture = Fixture(defaultProject: MemoryDefaultProject(globex.id))
        defer { fixture.cleanup() }
        try await fixture.start(TaskListResources(tasks: [], projects: [globex, initech], active: nil))
        fixture.features.taskGroups.show(only: ProjectFilter(projectID: globex.id))
        fixture.taskCreation.open(projectID: initech.id)
        XCTAssertEqual(fixture.taskCreation.project, .existing(initech.id))
    }
}
