import XCTest
@testable import TrackerClient

final class DetailDestinationTests: XCTestCase {
    @MainActor
    func testBeforeTheFirstTaskListNothingIsSelectedAndThePillShows() async {
        let catalog = TaskCatalogStore()
        let navigation = NavigationStore(catalog: catalog)

        let destination = navigation.destination

        XCTAssertEqual(destination, .nothingSelected)
        XCTAssertEqual(destination.title, "Time Tracker")
        XCTAssertTrue(destination.showsTrackingPill)
    }

    @MainActor
    func testTheSelectedTaskNamesTheWindow() async {
        let catalog = TaskCatalogStore()
        let navigation = NavigationStore(catalog: catalog)
        _ = catalog.acceptTaskList([firstTask, secondTask], previousActive: nil, active: nil)

        let destination = navigation.destination

        XCTAssertEqual(destination, .task(firstTask))
        XCTAssertEqual(destination.title, firstTask.name)
        XCTAssertTrue(destination.showsTrackingPill)
    }

    @MainActor
    func testAnEmptyTabSelectsNothing() async {
        let catalog = TaskCatalogStore()
        let navigation = NavigationStore(catalog: catalog)
        _ = catalog.acceptTaskList([firstTask], previousActive: nil, active: nil)
        catalog.changeTab(.archived)

        let destination = navigation.destination

        XCTAssertEqual(destination, .nothingSelected)
        XCTAssertEqual(destination.title, "Time Tracker")
        XCTAssertTrue(destination.showsTrackingPill)
    }

    @MainActor
    func testTheSelectedOverviewNamesTheWindow() async {
        let catalog = TaskCatalogStore()
        let navigation = NavigationStore(catalog: catalog)
        _ = catalog.acceptTaskList([firstTask], previousActive: nil, active: nil)
        navigation.showDayOverview()

        let destination = navigation.destination

        XCTAssertEqual(destination, .dayOverview)
        XCTAssertEqual(destination.title, "Day Overview")
        XCTAssertTrue(destination.showsTrackingPill)
    }

    @MainActor
    func testWithoutTasksTheEmptyStateReplacesTheSelectedOverviewAndItsTitle() async {
        let catalog = TaskCatalogStore()
        let navigation = NavigationStore(catalog: catalog)
        navigation.showDayOverview()
        _ = catalog.acceptTaskList([], previousActive: nil, active: nil)

        let destination = navigation.destination

        XCTAssertEqual(destination, .noTasks)
        XCTAssertEqual(destination.title, "Time Tracker", "The title follows the empty state, not the overview.")
        XCTAssertFalse(destination.showsTrackingPill)
    }

    @MainActor
    func testTheFirstTaskBringsBackTheSelectedOverview() async {
        let catalog = TaskCatalogStore()
        let navigation = NavigationStore(catalog: catalog)
        navigation.showDayOverview()
        _ = catalog.acceptTaskList([], previousActive: nil, active: nil)
        _ = catalog.acceptTaskList([firstTask], previousActive: nil, active: nil)

        let destination = navigation.destination

        XCTAssertEqual(destination, .dayOverview)
        XCTAssertEqual(destination.title, "Day Overview")
        XCTAssertTrue(destination.showsTrackingPill)
    }
}
