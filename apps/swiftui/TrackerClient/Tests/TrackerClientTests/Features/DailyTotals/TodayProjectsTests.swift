import XCTest
@testable import TrackerClient

/// Which projects the sidebar names under today's bar.
final class TodayProjectsTests: XCTestCase {
    @MainActor
    private func names(_ filter: ProjectFilter? = nil, limit: Int = 3) -> TodayProjects {
        let projects = ["Acme", "Globex", "Initech", "Umbrella", "Wayne"].map {
            ProjectItem(id: $0.lowercased(), name: $0, archived: false)
        }
        let groups = [("globex", 90), ("acme", 80), ("umbrella", 70), ("initech", 60), (nil, 50)].map {
            DailyTotalShareGroup(projectID: $0, seconds: $1, shares: [])
        }
        return TodayProjects(groups: groups, projects: projects, filter: filter, limit: limit)
    }

    @MainActor
    func testTheFirstProjectsAreNamedAndTheOthersCounted() async {
        let today = names()
        XCTAssertEqual(today.entries.map(\.name), ["Globex", "Acme", "Umbrella"])
        XCTAssertEqual(today.entries.map(\.seconds), [90, 80, 70])
        XCTAssertEqual(today.entries.map(\.isFiltered), [false, false, false])
        XCTAssertEqual(today.others, 2)
        XCTAssertEqual(names(limit: 9).entries.last?.name, "No project")
        XCTAssertEqual(names(limit: 9).others, 0)
    }

    @MainActor
    func testAFilteredProjectKeepsItsPlaceOrTakesTheLastOne() async {
        let shown = names(ProjectFilter(projectID: "acme"))
        XCTAssertEqual(shown.entries.map(\.name), ["Globex", "Acme", "Umbrella"])
        XCTAssertEqual(shown.entries.map(\.isFiltered), [false, true, false])

        let hidden = names(ProjectFilter(projectID: nil))
        XCTAssertEqual(hidden.entries.map(\.name), ["Globex", "Acme", "No project"])
        XCTAssertEqual(hidden.entries.last?.seconds, 50)
        XCTAssertEqual(hidden.entries.map(\.isFiltered), [false, false, true])
        XCTAssertEqual(hidden.others, 2)
        XCTAssertEqual(names(ProjectFilter(projectID: nil), limit: 1).entries.map(\.name), ["No project"])
    }

    @MainActor
    func testAFilteredProjectWithoutTimeTodayDoesNotCountAsOneOfTheOthers() async {
        let today = names(ProjectFilter(projectID: "wayne"))
        XCTAssertEqual(today.entries.map(\.name), ["Globex", "Acme", "Wayne"])
        XCTAssertNil(today.entries.last?.seconds)
        XCTAssertEqual(today.others, 3, "Umbrella, Initech and the time without a project.")
        XCTAssertEqual(today.entries.map(\.accessibilityLabel).suffix(2), ["Acme, 1 minute", "Wayne"])
    }
}
