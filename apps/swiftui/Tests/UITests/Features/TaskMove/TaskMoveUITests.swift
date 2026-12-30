import XCTest

final class TaskMoveUITests: TrackerUITestCase {
    func testATaskMovesToAnotherProjectToNoneAndToANewOne() throws {
        let acme = try fixture.createProject("Acme")
        let globex = try fixture.createProject("Globex")
        let task = try fixture.create("Code review", in: acme)
        let log = try fixture.start(task)
        launch()
        select(task)
        waitForText("task-details.project", containing: "Acme")

        chooseTaskProject("Globex")
        waitForText("task-details.project", containing: "Globex")
        XCTAssertEqual(try fixture.tasks().map(\.projectID), [globex.id])
        chooseTaskProject("No project")
        waitForText("task-details.project", containing: "No project")
        XCTAssertEqual(try fixture.tasks().map(\.projectID), [nil])

        chooseTaskProject("New project…")
        XCTAssertTrue(element("new-project.input").waitForExistence(timeout: timeout))
        app.typeText("Initech")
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

    func testSelectedTasksMoveTogetherThroughTheContextMenu() throws {
        let acme = try fixture.createProject("Acme")
        let globex = try fixture.createProject("Globex")
        let first = try fixture.create("First", in: acme)
        let second = try fixture.create("Second", in: globex)
        let other = try fixture.create("Other", in: acme)
        launch()
        select(first)
        XCUIElement.perform(withKeyModifiers: .command) { taskRow(second).click() }
        XCTAssertTrue(app.staticTexts["2 tasks selected"].waitForExistence(timeout: timeout))

        taskRow(second).rightClick()
        let submenu = app.menuItems["Move 2 tasks to project"]
        XCTAssertTrue(submenu.waitForExistence(timeout: timeout))
        submenu.hover()
        let choice = submenu.menuItems["No project"]
        XCTAssertTrue(choice.waitForExistence(timeout: timeout))
        choice.click()
        waitUntil("Only the selected tasks move") {
            guard let tasks = try? self.fixture.tasks() else { return false }
            let projectIDs = Dictionary(uniqueKeysWithValues: tasks.map { ($0.id, $0.projectID) })
            return projectIDs == [first.id: nil, second.id: nil, other.id: acme.id]
        }
        XCTAssertTrue(app.staticTexts["2 tasks selected"].waitForExistence(timeout: timeout))

        // ⌘-click deselects one, and the last one stays selected in the list and in the detail pane.
        XCUIElement.perform(withKeyModifiers: .command) { taskRow(second).click() }
        waitUntil("The other task shows") { self.element("task-details.task.\(first.id)").exists }
        XCUIElement.perform(withKeyModifiers: .command) { taskRow(first).click() }
        waitUntil("The list keeps the shown task selected") {
            self.taskSidebar.outlineRows.allElementsBoundByIndex.filter(\.isSelected).count == 1
        }
        XCTAssertTrue(element("task-details.task.\(first.id)").exists)
    }

    func testDraggingASelectedTaskMovesAllSelectedOnesToAProjectToNoneAndToATasksProject() throws {
        let acme = try fixture.createProject("Acme")
        let globex = try fixture.createProject("Globex")
        let first = try fixture.create("First", in: acme)
        let second = try fixture.create("Second", in: acme)
        let other = try fixture.create("Other", in: acme)
        launch()
        select(first)
        XCUIElement.perform(withKeyModifiers: .command) { taskRow(second).click() }
        XCTAssertTrue(app.staticTexts["2 tasks selected"].waitForExistence(timeout: timeout))

        // Globex and No project have no tasks before the drop.
        let drops = [
            (element("task-sidebar.group.\(globex.id)"), globex.id), (element("task-sidebar.group.none"), nil),
            (taskRow(other), acme.id),
        ]
        for (target, projectID) in drops {
            taskRow(second).click(forDuration: 0.2, thenDragTo: target)
            waitUntil("Only the selected tasks move") {
                guard let tasks = try? self.fixture.tasks() else { return false }
                let projectIDs = Dictionary(uniqueKeysWithValues: tasks.map { ($0.id, $0.projectID) })
                return projectIDs == [first.id: projectID, second.id: projectID, other.id: acme.id]
            }
            XCTAssertTrue(app.staticTexts["2 tasks selected"].waitForExistence(timeout: timeout))
            waitUntil("The next move is possible") { self.element("selected-tasks.move").isEnabled }
        }
    }

    /// Chooses `title` in the menu under the task's name.
    private func chooseTaskProject(_ title: String) {
        let menu = element("task-details.project")
        waitUntil("The project menu is enabled") { menu.exists && menu.isEnabled }
        menu.click()
        let item = menu.menuItems[title]
        XCTAssertTrue(item.waitForExistence(timeout: timeout))
        item.click()
    }
}
