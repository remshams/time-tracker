import Foundation
import XCTest
@testable import TrackerClient

@MainActor
final class ProjectStoreTests: XCTestCase {
    private let globex = ProjectItem(id: "globex", name: "Globex", archived: false)
    private let acme = ProjectItem(id: "acme", name: "acme", archived: false)
    private let initech = ProjectItem(id: "initech", name: "Initech", archived: true)

    func testProjectsLoadWithTheTaskListSortedByNameAndArchivedOnesTakeNoTasks() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        let assigned = TaskItem(id: "a", name: "Assigned", archived: false, latestStart: nil, projectId: globex.id)
        let kept = TaskItem(id: "k", name: "Kept", archived: false, latestStart: nil, projectId: initech.id)
        let free = TaskItem(id: "f", name: "Free", archived: false, latestStart: nil)
        XCTAssertEqual(fixture.features.projects.projects, [])
        try await fixture.start(
            TaskListResources(tasks: [assigned, kept, free], projects: [initech, globex, acme], active: nil))
        let projects = fixture.features.projects
        XCTAssertEqual(projects.projects, [acme, globex, initech])
        XCTAssertEqual(projects.openProjects, [acme, globex])
        XCTAssertEqual(projects.project(of: assigned), globex)
        XCTAssertEqual(projects.project(of: kept), initech, "An archived project keeps its tasks.")
        XCTAssertNil(projects.project(of: free))
        XCTAssertEqual([globex.id, nil].map { projects.name(projectID: $0) }, ["Globex", nil])
    }

    func testAReloadReplacesTheProjectsAndAnUnchangedOneNotifiesNoReader() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        try await fixture.start(TaskListResources(tasks: [], projects: [globex, acme], active: nil))
        let projects = fixture.features.projects
        let probe = ObservationProbe { _ = projects.projects }
        for (reply, changes) in [([acme, globex], false), ([globex], true)] {
            fixture.sync.refresh()
            let reload = try await fixture.client.next()
            try await fixture.update("the reloaded projects") {
                reload.succeed(TaskListResources(tasks: [], projects: reply, active: nil))
            }
            XCTAssertEqual(projects.projects, reply)
            XCTAssertEqual(probe.consume(), changes)
        }
    }

    func testACreatedProjectJoinsTheListWithoutAReload() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        try await fixture.start(TaskListResources(tasks: [], projects: [globex], active: nil))
        let projects = fixture.features.projects
        let creating = Task { try await projects.create(name: " acme ", occurredAt: "now") }
        let request = try await fixture.client.next()
        XCTAssertEqual(request.operation, .createProject(name: " acme ", at: "now"))
        request.saved(project: acme)
        let created = try await fixture.taskValue(creating)
        XCTAssertEqual(created, acme)
        XCTAssertEqual(projects.projects, [acme, globex])
    }

    func testARefusedProjectLeavesTheListAlone() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        try await fixture.start(TaskListResources(tasks: [], projects: [globex], active: nil))
        let projects = fixture.features.projects
        let creating = Task { () -> String? in
            do {
                _ = try await projects.create(name: "globex", occurredAt: "now")
                return nil
            } catch { return error.localizedDescription }
        }
        let request = try await fixture.client.next()
        request.fail(BridgeFailure(message: "Another project already has this name"))
        let message = try await fixture.taskValue(creating)
        XCTAssertEqual(message, "Another project already has this name")
        XCTAssertEqual(projects.projects, [globex])
    }

    func testTheDefaultProjectIsSavedAndAppliesOnlyWhileItTakesTasks() async throws {
        let saved = MemoryDefaultProject(globex.id)
        let fixture = Fixture(defaultProject: saved)
        defer { fixture.cleanup() }
        let projects = fixture.features.projects
        XCTAssertNil(projects.defaultProject, "Nothing is loaded yet.")
        try await fixture.start(TaskListResources(tasks: [], projects: [globex, acme, initech], active: nil))
        XCTAssertEqual(projects.defaultProject, globex)
        projects.setDefaultProject(id: globex.id)
        XCTAssertEqual(saved.writes, [], "An unchanged choice isn't saved again.")
        projects.setDefaultProject(id: acme.id)
        XCTAssertEqual(projects.defaultProject, acme)

        let archived = ProjectItem(id: acme.id, name: acme.name, archived: true)
        for (reply, expected) in [([archived], nil), ([globex], nil), ([acme], acme)] {
            fixture.sync.refresh()
            let reload = try await fixture.client.next()
            try await fixture.update("the reloaded projects") {
                reload.succeed(TaskListResources(tasks: [], projects: reply, active: nil))
            }
            XCTAssertEqual(projects.defaultProject, expected)
        }
        XCTAssertEqual(saved.writes, [acme.id], "A project that is gone for a while stays saved.")
        projects.setDefaultProject(id: nil)
        XCTAssertNil(projects.defaultProject)
        XCTAssertEqual(saved.writes, [acme.id, nil])
    }
}
