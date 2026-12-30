import Foundation
import XCTest
@testable import TrackerClient

/// The sidebar's groups: which there are, their order, and which are collapsed.
@MainActor
final class TaskGroupTests: XCTestCase {
    private let acme = ProjectItem(id: "acme", name: "Acme", archived: false)
    private let globex = ProjectItem(id: "globex", name: "Globex", archived: false)
    private let initech = ProjectItem(id: "initech", name: "Initech", archived: false)
    private let now = "2025-01-01T00:00:00.000Z"

    private func task(_ id: String, in project: ProjectItem?, archived: Bool = false, day: Int? = nil) -> TaskItem {
        TaskItem(
            id: id, name: id, archived: archived, latestStart: day.map { "2024-12-0\($0)T08:00:00.000Z" },
            projectId: project?.id)
    }

    private func list(
        _ tasks: [TaskItem], _ projects: [ProjectItem], active: WorklogItem? = nil
    ) -> TaskListResources {
        TaskListResources(tasks: tasks, projects: projects, active: active)
    }

    private func start(_ resources: TaskListResources, collapsed: Set<String> = []) async throws
        -> (Fixture, TaskGroupStore, MemoryCollapsedGroups)
    {
        let saved = MemoryCollapsedGroups(collapsed)
        let fixture = Fixture(collapsedGroups: saved)
        try await fixture.start(resources)
        return (fixture, fixture.features.taskGroups, saved)
    }

    /// Each group as its title and the rows it shows.
    private func shown(_ groups: TaskGroupStore) -> [String] {
        groups.groups.map { "\($0.title): \($0.visibleTasks.map(\.id).joined(separator: " "))" }
    }

    func testWithoutAProjectThereAreNoGroups() async throws {
        let (fixture, groups, _) = try await start(list([task("a", in: nil)], []))
        defer { fixture.cleanup() }
        XCTAssertEqual(groups.groups, [])
    }

    func testTheLastTrackedProjectComesFirstThenNamesAndNoProjectLast() async throws {
        let umbrella = ProjectItem(id: "umbrella", name: "Umbrella", archived: false)
        let (fixture, groups, _) = try await start(
            list(
                [
                    task("old", in: acme, day: 1), task("older", in: acme, day: 2),
                    task("done", in: globex, archived: true, day: 5), task("open", in: globex),
                    task("loose", in: nil, day: 9),
                ], [umbrella, initech, globex, acme]))
        defer { fixture.cleanup() }
        XCTAssertEqual(
            shown(groups), ["Globex: open", "Acme: older old", "Initech: ", "Umbrella: ", "No project: loose"],
            "An archived task's time counts for the order, and the tasks keep the catalog's order.")
        XCTAssertEqual(groups.groups.map(\.offersNewTask), [true, true, true, true, false])
        XCTAssertEqual(groups.groups.map(\.countText), ["1 task", "2 tasks", "No tasks", "No tasks", "1 task"])

        fixture.features.taskCatalog.changeTab(.archived)
        XCTAssertEqual(shown(groups), ["Globex: done"], "The Archived tab lists only projects with archived tasks.")
        XCTAssertEqual(groups.groups.map(\.offersNewTask), [false])
    }

    func testAnArchivedProjectShowsItsTasksButTakesNoNewOnes() async throws {
        let old = ProjectItem(id: "old", name: "Old", archived: true)
        let empty = ProjectItem(id: "empty", name: "Empty", archived: true)
        let (fixture, groups, _) = try await start(list([task("a", in: old)], [old, empty]))
        defer { fixture.cleanup() }
        XCTAssertEqual(shown(groups), ["Old: a"])
        XCTAssertEqual(groups.groups.map(\.offersNewTask), [false])
    }

    func testCollapsingHidesTheTasksAndIsSaved() async throws {
        let (fixture, groups, saved) = try await start(
            list([task("a", in: acme, day: 2), task("b", in: nil)], [acme, globex]))
        defer { fixture.cleanup() }
        groups.toggle(groups.groups[0])
        XCTAssertEqual(shown(groups), ["Acme: ", "Globex: ", "No project: b"])
        XCTAssertEqual(groups.groups.map(\.isCollapsed), [true, false, false])
        XCTAssertEqual(groups.groups[0].countText, "1 task")
        XCTAssertEqual(saved.saved, [acme.id])

        groups.toggle(groups.groups[1])
        XCTAssertEqual(saved.saves, 1, "A project without tasks has nothing to collapse.")
        groups.toggle(groups.groups[0])
        XCTAssertEqual(shown(groups), ["Acme: a", "Globex: ", "No project: b"])
        XCTAssertEqual(saved.saved, [])
    }

    func testCollapseAllAndExpandAllKeepOtherConnectionsGroups() async throws {
        let (fixture, groups, saved) = try await start(
            list([task("a", in: acme), task("b", in: nil)], [acme, globex]), collapsed: [acme.id, "elsewhere"])
        defer { fixture.cleanup() }
        XCTAssertEqual(shown(groups), ["Acme: ", "Globex: ", "No project: b"], "The saved groups start collapsed.")
        groups.collapseAll()
        XCTAssertEqual(shown(groups), ["Acme: ", "Globex: ", "No project: "])
        XCTAssertEqual(saved.saved, [acme.id, TaskGroup.noProjectID, "elsewhere"])
        groups.expandAll()
        XCTAssertEqual(shown(groups), ["Acme: a", "Globex: ", "No project: b"])
        XCTAssertEqual(saved.saved, ["elsewhere"])
    }

    func testOnlyACollapsedGroupNamesItsRunningTask() async throws {
        let (fixture, groups, _) = try await start(list([task("a", in: acme), task("b", in: globex)], [acme, globex]))
        defer { fixture.cleanup() }
        XCTAssertNil(groups.groups[0].hiddenRunningTask(activeTaskID: "a"), "The row shows it.")
        groups.collapseAll()
        XCTAssertEqual(groups.groups[0].hiddenRunningTask(activeTaskID: "a")?.id, "a")
        XCTAssertNil(groups.groups[1].hiddenRunningTask(activeTaskID: "a"))
        XCTAssertNil(groups.groups[0].hiddenRunningTask(activeTaskID: nil))
    }

    func testVoiceOverReadsTheStateTheCountTheTimeAndTheRunningTask() async throws {
        let running = task("Review", in: acme)
        let (fixture, groups, _) = try await start(list([running], [acme, globex]))
        defer { fixture.cleanup() }
        XCTAssertEqual(
            groups.groups[0].accessibilityValue(seconds: nil, runningTask: nil), "Expanded, 1 task")
        XCTAssertEqual(groups.groups[1].accessibilityValue(seconds: nil, runningTask: nil), "No tasks")
        groups.collapseAll()
        XCTAssertEqual(
            groups.groups[0].accessibilityValue(seconds: 3600, runningTask: running),
            "Collapsed, 1 task, 1 hour today, tracking Review")
    }

    func testShowingATaskExpandsItsProjectAndStartingOneDoesNot() async throws {
        let (fixture, groups, saved) = try await start(
            list([task("a", in: acme), task("b", in: globex)], [acme, globex]), collapsed: [acme.id, globex.id])
        defer { fixture.cleanup() }
        fixture.features.tracking.startTracking(taskID: "b")
        XCTAssertEqual(saved.saved, [acme.id, globex.id])
        fixture.features.navigation.showTask(id: "b")
        XCTAssertEqual(shown(groups), ["Acme: ", "Globex: b"])
    }

    func testAFilterShowsOnlyItsProjectExpandedInBothTabs() async throws {
        let (fixture, groups, saved) = try await start(
            list(
                [
                    task("a", in: acme), task("b", in: globex), task("old", in: globex, archived: true),
                    task("c", in: nil),
                ], [acme, globex, initech]), collapsed: [globex.id])
        defer { fixture.cleanup() }
        groups.show(only: ProjectFilter(projectID: globex.id))
        XCTAssertEqual(shown(groups), ["Globex: b"], "A filtered project shows its tasks although it is collapsed.")
        groups.toggle(groups.groups[0])
        XCTAssertEqual(shown(groups), ["Globex: b"])
        XCTAssertEqual(groups.groups[0].accessibilityValue(seconds: nil, runningTask: nil), "1 task")
        XCTAssertEqual(groups.groups.map(\.offersNewTask), [true])
        XCTAssertEqual(saved.saves, 0)

        fixture.features.taskCatalog.changeTab(.archived)
        XCTAssertEqual(shown(groups), ["Globex: old"])
        XCTAssertEqual(groups.groups.map(\.offersNewTask), [false])
        groups.show(only: ProjectFilter(projectID: acme.id))
        XCTAssertEqual(shown(groups), ["Acme: "], "The heading stays, so the list isn't blank.")
        fixture.features.taskCatalog.changeTab(.active)
        groups.show(only: ProjectFilter(projectID: nil))
        XCTAssertEqual(shown(groups), ["No project: c"])
        XCTAssertEqual(groups.groups.map(\.offersNewTask), [false])
        groups.show(only: nil)
        XCTAssertEqual(shown(groups), ["Acme: a", "Globex: ", "Initech: ", "No project: c"])
    }

    func testShowingATaskOfAnotherProjectTurnsTheFilterOff() async throws {
        let (fixture, groups, _) = try await start(list([task("a", in: acme), task("b", in: globex)], [acme, globex]))
        defer { fixture.cleanup() }
        let filter = ProjectFilter(projectID: acme.id)
        groups.show(only: filter)
        fixture.features.navigation.showTask(id: "a")
        XCTAssertEqual(groups.filter, filter)
        fixture.features.navigation.showTask(id: "b")
        XCTAssertNil(groups.filter)
    }

    func testStartingATaskOfAnotherProjectTurnsTheFilterOffUnlessTheStartFails() async throws {
        for (taskID, fails, keeps) in [("a", false, true), ("b", false, false), ("b", true, true)] {
            let tasks = [task("a", in: acme), task("b", in: globex)]
            let (fixture, groups, _) = try await start(list(tasks, [acme, globex]))
            defer { fixture.cleanup() }
            groups.show(only: ProjectFilter(projectID: acme.id))
            fixture.features.tracking.startTracking(taskID: taskID)
            let request = try await fixture.client.next()
            XCTAssertNotNil(groups.filter, "The start isn't accepted yet.")
            if fails {
                request.fail(BridgeFailure(message: "Another worklog runs", kind: "conflict"))
                let reload = try await fixture.client.next()
                reload.succeed(list(tasks, [acme, globex]))
            } else {
                let running = WorklogItem(id: "w", taskId: taskID, start: now, end: nil)
                request.succeed(list(tasks, [acme, globex], active: running))
            }
            try await fixture.waitUntil("The start ends") { !fixture.features.tracking.isSubmitting }
            XCTAssertEqual(groups.filter != nil, keeps, "\(taskID), fails: \(fails)")
        }
    }

    func testAMovedTaskExpandsItsNewProjectUnlessTheMoveFails() async throws {
        for (projectID, group) in [(globex.id, globex.id), (nil, TaskGroup.noProjectID)] as [(String?, String)] {
            for fails in [false, true] {
                let collapsed: Set = [acme.id, group]
                let (fixture, _, saved) = try await start(
                    list([task("a", in: acme), task("b", in: globex), task("c", in: nil)], [acme, globex]),
                    collapsed: collapsed)
                defer { fixture.cleanup() }
                fixture.features.taskMove.move([task("a", in: acme)], to: projectID)
                let request = try await fixture.client.next()
                if fails {
                    request.fail(BridgeFailure(message: "Task changed in the meantime", kind: "conflict"))
                } else {
                    request.saved(
                        task: TaskItem(
                            id: "a", name: "a", archived: false, latestStart: nil, projectId: projectID))
                }
                let reload = try await fixture.client.next()
                XCTAssertEqual(reload.operation, .refresh(.local))
                try await fixture.update("the reload") {
                    reload.succeed(
                        list([task("a", in: acme), task("b", in: globex), task("c", in: nil)], [acme, globex]))
                }
                XCTAssertEqual(saved.saved, fails ? collapsed : [acme.id])
            }
        }
    }

    func testARestoredTaskExpandsItsProject() async throws {
        let (fixture, _, saved) = try await start(
            list([task("a", in: acme, archived: true)], [acme]), collapsed: [acme.id])
        defer { fixture.cleanup() }
        fixture.taskArchiving.unarchive(taskID: "a")
        let request = try await fixture.client.next()
        request.saved(task: task("a", in: acme))
        let reload = try await fixture.client.next()
        reload.succeed(list([task("a", in: acme)], [acme]))
        let history = try await fixture.client.next()
        history.succeed(emptyPage)
        try await fixture.settled()
        XCTAssertEqual(saved.saved, [])
    }

    func testTheHeadingsPlusOpensNewTaskWithItsProjectAndCreatingExpandsIt() async throws {
        let (fixture, groups, _) = try await start(list([task("a", in: acme)], [acme]), collapsed: [acme.id])
        defer { fixture.cleanup() }
        fixture.taskCreation.open(projectID: acme.id)
        XCTAssertEqual(fixture.taskCreation.project, .existing(acme.id))
        fixture.taskCreation.setName("Planning")
        fixture.taskCreation.submit()
        let creation = try await fixture.client.next()
        XCTAssertEqual(creation.operation, .create(name: "Planning", project: acme.id, at: now))
        let created = task("z", in: acme)
        creation.created(taskID: created.id, resources: list([task("a", in: acme), created], [acme]))
        let history = try await fixture.client.next()
        history.succeed(emptyPage)
        try await fixture.settled()
        XCTAssertEqual(shown(groups), ["Acme: a z"])
    }

    func testHidingTasksDeselectsThemUnlessOnlyOneIsSelected() async throws {
        let tasks = [task("a", in: acme), task("b", in: acme), task("c", in: globex), task("d", in: globex)]
        let hides: [(String, (TaskGroupStore) -> Void)] = [
            ("collapsing", { $0.toggle($0.groups[0]) }),
            ("filtering", { $0.show(only: ProjectFilter(projectID: "globex")) }),
        ]
        for (name, hide) in hides {
            let (fixture, groups, _) = try await start(list(tasks, [acme, globex]))
            defer { fixture.cleanup() }
            let navigation = fixture.features.navigation
            navigation.showTask(id: "a")
            navigation.select(["a", "b", "c", "d"])
            hide(groups)
            XCTAssertEqual(navigation.selectedTaskIDs, ["c", "d"], name)
        }

        let (fixture, groups, _) = try await start(list(tasks, [acme, globex]))
        defer { fixture.cleanup() }
        let navigation = fixture.features.navigation
        navigation.select(["b", "c"])
        groups.toggle(groups.groups[0])
        XCTAssertEqual(navigation.shownTaskID, "c", "The only one left shows its details.")
        navigation.select(["c", "d"])
        groups.collapseAll()
        XCTAssertEqual(navigation.shownTaskID, "c", "As without several, a hidden task stays open.")
        groups.toggle(groups.groups[0])
        navigation.select(["a", "c"])
        XCTAssertEqual(navigation.shownTaskID, "a", "The hidden task doesn't join the newly selected one.")
    }

    func testTurningTheFilterOffDeselectsTheTasksOfACollapsedProject() async throws {
        let (fixture, groups, _) = try await start(
            list([task("a", in: acme), task("b", in: acme), task("c", in: globex)], [acme, globex]),
            collapsed: [acme.id])
        defer { fixture.cleanup() }
        groups.show(only: ProjectFilter(projectID: acme.id))
        fixture.features.navigation.select(["a", "b"])
        XCTAssertEqual(fixture.features.navigation.selectedTaskIDs, ["a", "b"])
        groups.show(only: nil)
        XCTAssertEqual(fixture.features.navigation.shownTaskID, "a")
    }
}
