import XCTest
@testable import TrackerClient

final class NavigationStoreTests: XCTestCase {
    @MainActor
    private func navigation() -> (NavigationStore, TaskCatalogStore) {
        let catalog = TaskCatalogStore()
        _ = catalog.acceptTaskList([firstTask, secondTask, archivedTask], previousActive: nil, active: nil)
        return (NavigationStore(catalog: catalog), catalog)
    }

    @MainActor
    func testTheOverviewTakesTheFocusOnlyWhenAskedAndOnce() async {
        let (navigation, _) = navigation()
        XCTAssertFalse(navigation.dayOverviewAwaitsFocus)
        navigation.showDayOverview()
        XCTAssertFalse(navigation.dayOverviewAwaitsFocus, "A click leaves the keyboard in the sidebar.")

        navigation.showDayOverview(focused: true)
        XCTAssertTrue(navigation.dayOverviewAwaitsFocus, "The shortcut also asks while the overview shows.")
        navigation.dayOverviewTookFocus()
        XCTAssertFalse(navigation.dayOverviewAwaitsFocus)
        XCTAssertTrue(navigation.showsDayOverview)
    }

    @MainActor
    func testATaskEndsTheOverviewsRequestForTheFocus() async {
        let (navigation, _) = navigation()
        navigation.showDayOverview(focused: true)
        navigation.showTask(id: secondTask.id)

        XCTAssertFalse(navigation.dayOverviewAwaitsFocus)
    }

    @MainActor
    func testShowingTheOverviewHidesTheTaskAndTheTabKeepsItForLater() async {
        let (navigation, catalog) = navigation()
        navigation.showTask(id: secondTask.id)
        XCTAssertFalse(navigation.showsDayOverview)
        XCTAssertEqual(navigation.shownTaskID, secondTask.id)

        navigation.showDayOverview()
        XCTAssertEqual(navigation.pane, .dayOverview)
        XCTAssertTrue(navigation.showsDayOverview)
        XCTAssertNil(navigation.shownTaskID)
        XCTAssertNil(navigation.shownTask)
        XCTAssertEqual(catalog.selectedTaskID, secondTask.id, "The catalog keeps the tab's task.")

        catalog.changeTab(.archived)
        XCTAssertTrue(navigation.showsDayOverview, "The overview belongs to neither tab.")
        XCTAssertNil(navigation.shownTaskID)
        catalog.changeTab(.active)
        XCTAssertTrue(navigation.showsDayOverview)

        XCTAssertFalse(catalog.acceptTaskList([firstTask, secondTask, archivedTask], previousActive: nil, active: nil))
        XCTAssertTrue(navigation.showsDayOverview, "A reload keeps the overview.")

        navigation.showTask(id: secondTask.id)
        XCTAssertEqual(navigation.pane, .task)
        XCTAssertEqual(navigation.shownTaskID, secondTask.id)
        XCTAssertEqual(navigation.shownTask, secondTask)
    }

    @MainActor
    func testShowingTheTabsSelectedTaskAgainLeavesTheOverview() async {
        let (navigation, catalog) = navigation()
        XCTAssertEqual(catalog.selectedTaskID, firstTask.id)
        navigation.showDayOverview()
        navigation.showTask(id: firstTask.id)
        XCTAssertFalse(navigation.showsDayOverview)
        XCTAssertEqual(navigation.shownTaskID, firstTask.id)

        navigation.showDayOverview()
        navigation.showTask(id: "missing")
        XCTAssertTrue(navigation.showsDayOverview, "A task the catalog doesn't hold keeps the overview.")
        XCTAssertEqual(catalog.selectedTaskID, firstTask.id)
    }

    @MainActor
    func testShowingATaskChangesToItsTab() async {
        let (navigation, catalog) = navigation()
        navigation.showDayOverview()
        navigation.showTask(id: archivedTask.id)
        XCTAssertFalse(navigation.showsDayOverview)
        XCTAssertEqual(navigation.shownTaskID, archivedTask.id)
        XCTAssertEqual(catalog.tab, .archived)
    }

    @MainActor
    func testACreatedTaskShowsOnlyWhenTheCatalogHoldsIt() async {
        let (navigation, catalog) = navigation()
        navigation.showDayOverview()
        navigation.show(secondTask)
        XCTAssertFalse(navigation.showsDayOverview)
        XCTAssertEqual(navigation.shownTaskID, secondTask.id)

        navigation.showDayOverview()
        catalog.changeTab(.archived)
        navigation.show(TaskItem(id: "unloaded", name: "Unloaded", archived: false, latestStart: nil))
        XCTAssertTrue(navigation.showsDayOverview, "A task the catalog doesn't hold can't replace the overview.")
        XCTAssertEqual(catalog.tab, .active, "The created task's tab still shows.")
    }

    @MainActor
    func testAConnectionChangeKeepsTheOverview() async {
        let (navigation, catalog) = navigation()
        navigation.showDayOverview()
        catalog.acceptConnection()
        XCTAssertTrue(navigation.showsDayOverview)
        _ = catalog.acceptTaskList([secondTask], previousActive: nil, active: nil)
        XCTAssertTrue(navigation.showsDayOverview)
        XCTAssertNil(navigation.shownTaskID)
    }

    @MainActor
    func testSeveralSelectedTasksReplaceTheShownTaskUntilOneIsLeft() async {
        let (navigation, catalog) = navigation()
        navigation.showDayOverview()
        navigation.select([secondTask.id, firstTask.id])
        XCTAssertFalse(navigation.showsDayOverview)
        XCTAssertEqual(navigation.destination, .tasks([firstTask, secondTask]), "The sidebar's order counts.")
        XCTAssertEqual(navigation.destination.title, "2 tasks selected")
        XCTAssertEqual(navigation.selectedTaskIDs, [firstTask.id, secondTask.id])
        XCTAssertNil(navigation.shownTaskID, "The history loads no task.")
        XCTAssertNil(navigation.shownTask, "The tracking pill offers no task.")

        navigation.select([secondTask.id])
        XCTAssertEqual(navigation.destination, .task(secondTask))
        XCTAssertEqual(navigation.selectedTaskIDs, [secondTask.id])
        navigation.select([])
        XCTAssertEqual(navigation.destination, .task(secondTask), "The tab keeps a selected task.")

        navigation.select([firstTask.id, secondTask.id])
        navigation.showTask(id: secondTask.id)
        XCTAssertEqual(navigation.destination, .task(secondTask), "A click on a selected task selects only that one.")
        XCTAssertEqual(catalog.selectedTaskID, secondTask.id)
    }

    @MainActor
    func testTheOverviewATabChangeAndAnotherConnectionDeselectSeveralTasks() async {
        let (navigation, catalog) = navigation()
        navigation.showTask(id: secondTask.id)
        navigation.select([firstTask.id, secondTask.id])
        navigation.showDayOverview()
        XCTAssertEqual(navigation.selectedTaskIDs, [])
        XCTAssertEqual(navigation.tasksForAction(on: firstTask), [firstTask])
        navigation.showTask(id: secondTask.id)
        XCTAssertEqual(navigation.selectedTaskIDs, [secondTask.id])

        navigation.select([firstTask.id, secondTask.id])
        catalog.changeTab(.archived)
        XCTAssertEqual(navigation.destination, .task(archivedTask))
        catalog.changeTab(.active)
        XCTAssertEqual(navigation.destination, .task(secondTask), "The task that was selected first comes back.")

        navigation.select([firstTask.id, secondTask.id])
        catalog.acceptConnection()
        XCTAssertEqual(navigation.selectedTaskIDs, [], "Another connection has other tasks.")
    }

    @MainActor
    func testAnActionOnASelectedTaskAppliesToAllAndOnAnotherOnlyToThatOne() async {
        let catalog = TaskCatalogStore()
        _ = catalog.acceptTaskList([firstTask, secondTask, thirdTask], previousActive: nil, active: nil)
        let navigation = NavigationStore(catalog: catalog)
        navigation.select([firstTask.id, thirdTask.id])
        XCTAssertEqual(navigation.tasksForAction(on: thirdTask), [firstTask, thirdTask])
        XCTAssertEqual(navigation.tasksForAction(on: secondTask), [secondTask])
        navigation.showTask(id: firstTask.id)
        XCTAssertEqual(navigation.tasksForAction(on: firstTask), [firstTask])
    }

    @MainActor
    func testAReloadDeselectsTheTasksThatLeftTheTab() async {
        let catalog = TaskCatalogStore()
        let navigation = NavigationStore(catalog: catalog)
        func load(_ tasks: [TaskItem]) { _ = catalog.acceptTaskList(tasks, previousActive: nil, active: nil) }
        load([firstTask, secondTask, thirdTask])
        navigation.select([firstTask.id, secondTask.id, thirdTask.id])
        load([firstTask, secondTask, thirdTask])
        XCTAssertEqual(navigation.selectedTaskIDs.count, 3)

        let archived = TaskItem(id: firstTask.id, name: firstTask.name, archived: true, latestStart: nil)
        load([archived, secondTask, thirdTask])
        XCTAssertEqual(navigation.destination, .tasks([secondTask, thirdTask]))
        load([archived, thirdTask])
        XCTAssertEqual(navigation.destination, .task(thirdTask))
        catalog.acceptConnection()
        XCTAssertEqual(navigation.selectedTaskIDs, [])
    }
}
