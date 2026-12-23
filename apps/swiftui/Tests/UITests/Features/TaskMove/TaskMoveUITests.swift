import XCTest

class TaskMoveUITests: TrackerUITestCase {
    func testATaskMovesToAnotherProjectToNoneAndToANewOne() throws {
        let acme = try fixture.createProject("Acme")
        let globex = try fixture.createProject("Globex")
        let task = try fixture.create("Code review", in: acme)
        let log = try fixture.start(task)
        launch()
        select(task)
        waitForText("task-details.project", containing: "Acme")

        chooseProject("Globex")
        waitForText("task-details.project", containing: "Globex")
        XCTAssertEqual(try fixture.tasks().map(\.projectID), [globex.id])
        chooseProject("No project")
        waitForText("task-details.project", containing: "No project")
        XCTAssertEqual(try fixture.tasks().map(\.projectID), [nil])

        chooseProject("New project…")
        XCTAssertTrue(element("new-project.input").waitForExistence(timeout: timeout))
        app.typeText("acme")
        app.buttons["new-project.submit"].click()
        waitForText("new-project.error", containing: "already has this name")
        XCTAssertEqual(try fixture.projects(), [acme, globex])
        replaceText(app.textFields["new-project.input"], "Initech")
        app.typeKey(.return, modifierFlags: [])
        waitUntil("The New project dialog closes") { !self.element("new-project.input").exists }
        waitForText("task-details.project", containing: "Initech")
        let initech = try XCTUnwrap(fixture.projects().first { $0.name == "Initech" })
        XCTAssertEqual(try fixture.tasks().map(\.projectID), [initech.id])
        XCTAssertEqual(try fixture.activeWorklog(), log, "The timer keeps running.")
    }

    func testTheContextMenuMovesATaskThatIsNotSelected() throws {
        let acme = try fixture.createProject("Acme")
        let selected = try fixture.create("Selected")
        let target = try fixture.create("Unselected")
        launch()
        select(selected)
        taskRow(target).rightClick()
        app.menuItems["Project"].hover()
        let choice = app.menuItems["Project"].menuItems["Acme"]
        XCTAssertTrue(choice.waitForExistence(timeout: timeout))
        choice.click()
        waitUntil("The unselected task moves") {
            (try? self.fixture.tasks().first { $0.id == target.id }?.projectID) == acme.id
        }
        XCTAssertNil(try XCTUnwrap(fixture.tasks().first { $0.id == selected.id }).projectID)
        waitForText("task-details.project", containing: "No project")
    }

    /// Chooses `title` in the menu under the task's name.
    private func chooseProject(_ title: String) {
        let menu = element("task-details.project")
        waitUntil("The project menu is enabled") { menu.exists && menu.isEnabled }
        menu.click()
        let item = menu.menuItems[title]
        XCTAssertTrue(item.waitForExistence(timeout: timeout))
        item.click()
    }
}

final class ServerTaskMoveUITests: TaskMoveUITests {
    override var fixtureSource: TrackerFixture.Source { .server }
}
