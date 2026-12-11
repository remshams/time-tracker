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
    func testShowingTheOverviewHidesTheTaskAndTheTabKeepsItForLater() async {
        let (navigation, catalog) = navigation()
        navigation.showTask(id: secondTask.id)
        XCTAssertFalse(navigation.showsDayOverview)
        XCTAssertEqual(navigation.selectedTaskID, secondTask.id)

        navigation.showDayOverview()
        XCTAssertEqual(navigation.pane, .dayOverview)
        XCTAssertTrue(navigation.showsDayOverview)
        XCTAssertNil(navigation.selectedTaskID)
        XCTAssertNil(navigation.selectedTask)
        XCTAssertEqual(catalog.selectedTaskID, secondTask.id, "The catalog keeps the tab's task.")

        navigation.showTask(id: nil)
        XCTAssertTrue(navigation.showsDayOverview, "A click on empty space in the sidebar keeps the overview.")

        catalog.changeTab(.archived)
        XCTAssertTrue(navigation.showsDayOverview, "The overview belongs to neither tab.")
        XCTAssertNil(navigation.selectedTaskID)
        catalog.changeTab(.active)
        XCTAssertTrue(navigation.showsDayOverview)

        XCTAssertFalse(catalog.acceptTaskList([firstTask, secondTask, archivedTask], previousActive: nil, active: nil))
        XCTAssertTrue(navigation.showsDayOverview, "A reload keeps the overview.")

        navigation.showTask(id: secondTask.id)
        XCTAssertEqual(navigation.pane, .task)
        XCTAssertEqual(navigation.selectedTaskID, secondTask.id)
        XCTAssertEqual(navigation.selectedTask, secondTask)
    }

    @MainActor
    func testShowingTheTabsSelectedTaskAgainLeavesTheOverview() async {
        let (navigation, catalog) = navigation()
        XCTAssertEqual(catalog.selectedTaskID, firstTask.id)
        navigation.showDayOverview()
        navigation.showTask(id: firstTask.id)
        XCTAssertFalse(navigation.showsDayOverview)
        XCTAssertEqual(navigation.selectedTaskID, firstTask.id)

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
        XCTAssertEqual(navigation.selectedTaskID, archivedTask.id)
        XCTAssertEqual(catalog.tab, .archived)
    }

    @MainActor
    func testACreatedTaskShowsOnlyWhenTheCatalogHoldsIt() async {
        let (navigation, catalog) = navigation()
        navigation.showDayOverview()
        navigation.show(secondTask)
        XCTAssertFalse(navigation.showsDayOverview)
        XCTAssertEqual(navigation.selectedTaskID, secondTask.id)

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
        XCTAssertNil(navigation.selectedTaskID)
    }
}
