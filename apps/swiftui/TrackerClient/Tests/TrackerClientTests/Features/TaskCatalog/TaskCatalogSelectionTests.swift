import XCTest
@testable import TrackerClient

final class TaskCatalogSelectionTests: XCTestCase {
    @MainActor
    private func catalog() -> (TaskCatalogStore, SelectionCalls) {
        let store = TaskCatalogStore()
        let calls = SelectionCalls()
        store.reloadHistory = { calls.history += 1 }
        store.dayOverviewSelectionChanged = { calls.overview += 1 }
        _ = store.acceptTaskList([firstTask, secondTask, archivedTask], previousActive: nil, active: nil)
        return (store, calls)
    }

    @MainActor
    func testSelectingTheOverviewClearsTheTaskAndKeepsTheTabsTaskForLater() async {
        let (store, calls) = catalog()
        store.select(secondTask.id)
        XCTAssertEqual(store.selection, .task(secondTask.id))
        calls.history = 0

        store.changeSelection(.dayOverview)
        XCTAssertEqual(store.selection, .dayOverview)
        XCTAssertTrue(store.showsDayOverview)
        XCTAssertNil(store.selectedTaskID)
        XCTAssertNil(store.selectedTask)
        XCTAssertEqual(calls.history, 1, "The history drops the task it showed.")
        XCTAssertEqual(calls.overview, 1)

        store.selectDayOverview()
        store.changeSelection(nil)
        XCTAssertEqual(store.selection, .dayOverview)
        XCTAssertEqual(calls.overview, 1)

        store.changeTab(.archived)
        XCTAssertEqual(store.selection, .dayOverview, "The overview belongs to neither tab.")
        XCTAssertNil(store.selectedTaskID)
        store.changeTab(.active)
        XCTAssertEqual(store.selection, .dayOverview)

        XCTAssertFalse(store.acceptTaskList([firstTask, secondTask, archivedTask], previousActive: nil, active: nil))
        XCTAssertEqual(store.selection, .dayOverview, "A reload doesn't select the first task.")

        store.changeSelection(.task(secondTask.id))
        XCTAssertEqual(store.selection, .task(secondTask.id))
        XCTAssertFalse(store.showsDayOverview)
        XCTAssertEqual(calls.overview, 2)

        store.selectDayOverview()
        store.changeTab(.archived)
        store.select(archivedTask.id)
        store.changeTab(.active)
        XCTAssertEqual(store.selectedTaskID, secondTask.id, "The active tab kept its task while the overview showed.")
    }

    @MainActor
    func testSelectingTheSameTaskAgainLeavesTheOverview() async {
        let (store, calls) = catalog()
        XCTAssertEqual(store.selectedTaskID, firstTask.id)
        store.selectDayOverview()
        store.select(firstTask.id)
        XCTAssertEqual(store.selection, .task(firstTask.id))
        XCTAssertEqual(calls.overview, 2)

        store.select("missing")
        store.select(archivedTask.id)
        XCTAssertEqual(store.selection, .task(firstTask.id))
        XCTAssertEqual(calls.overview, 2)
    }

    @MainActor
    func testShowingATaskLeavesTheOverview() async {
        let (store, calls) = catalog()
        store.selectDayOverview()
        store.showTask(id: archivedTask.id)
        XCTAssertEqual(store.selection, .task(archivedTask.id))
        XCTAssertEqual(store.tab, .archived)
        XCTAssertEqual(calls.overview, 2)

        store.selectDayOverview()
        store.showTask(id: archivedTask.id)
        XCTAssertEqual(store.selection, .task(archivedTask.id))
        XCTAssertEqual(calls.overview, 4)

        store.selectDayOverview()
        store.showTask(TaskItem(id: "unloaded", name: "Unloaded", archived: false, latestStart: nil))
        XCTAssertEqual(store.selection, .dayOverview, "A task the catalog doesn't hold can't replace the overview.")
        XCTAssertEqual(store.tab, .active)
        XCTAssertEqual(calls.overview, 5)
    }

    @MainActor
    func testAConnectionChangeKeepsTheOverview() async {
        let (store, _) = catalog()
        store.selectDayOverview()
        store.acceptConnection()
        XCTAssertEqual(store.selection, .dayOverview)
        _ = store.acceptTaskList([secondTask], previousActive: nil, active: nil)
        XCTAssertEqual(store.selection, .dayOverview)
        XCTAssertNil(store.selectedTaskID)
    }
}

@MainActor
private final class SelectionCalls {
    var history = 0
    var overview = 0
}
