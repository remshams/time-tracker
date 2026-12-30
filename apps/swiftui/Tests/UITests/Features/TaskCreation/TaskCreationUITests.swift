import XCTest

final class TaskCreationUITests: TrackerUITestCase {
    func testCommandNFocusesNameAndReturnCreatesDistinctDuplicateTask() throws {
        let existing = try fixture.create("Planning")
        launch()
        app.typeKey("n", modifierFlags: .command)
        XCTAssertTrue(element("task-name.input").waitForExistence(timeout: timeout))
        app.typeText(existing.name)
        app.typeKey(.return, modifierFlags: [])
        waitUntil("Return submits creation") { !self.element("task-name.input").exists }
        let tasks = try fixture.tasks()
        XCTAssertEqual(tasks.count, 2)
        XCTAssertEqual(Set(tasks.map(\.id)).count, 2)
        XCTAssertTrue(tasks.allSatisfy { $0.name == existing.name })
    }

    func testFileMenuAndContextMenuPresentOneSheetAndCancelWithoutWriting() throws {
        let task = try fixture.create("Context target")
        launch()
        app.menuBars.menuBarItems["File"].click()
        app.menuItems["New Task"].click()
        XCTAssertTrue(element("task-name.input").waitForExistence(timeout: timeout))
        XCTAssertEqual(app.sheets.count, 1)
        app.buttons["task-name.cancel"].click()
        waitUntil("First sheet closes") { !self.element("task-name.input").exists }
        taskRow(task).rightClick()
        app.menuItems["New task"].click()
        XCTAssertTrue(element("task-name.input").waitForExistence(timeout: timeout))
        app.typeText("Discarded draft")
        app.typeKey(.escape, modifierFlags: [])
        waitUntil("Escape closes creation") { !self.element("task-name.input").exists }
        XCTAssertEqual(try fixture.tasks().map(\.id), [task.id])
    }

    func testTasksAreCreatedInANewProjectAndThenInTheExistingOne() throws {
        launch()
        openCreation()
        app.typeText("Quarterly planning")
        chooseProject("New project…")
        XCTAssertTrue(element("task-creation.project-name").waitForExistence(timeout: timeout))
        app.typeText("Globex")
        app.typeKey(.return, modifierFlags: [])
        waitUntil("Creation in a new project closes") { !self.element("task-name.input").exists }
        let project = try XCTUnwrap(fixture.projects().first)
        XCTAssertEqual(project.name, "Globex")
        let planning = try XCTUnwrap(fixture.tasks().first)
        XCTAssertEqual(planning.name, "Quarterly planning")
        XCTAssertEqual(planning.projectID, project.id)
        select(planning)
        waitForText("task-details.project", containing: "Globex")

        openCreation()
        app.typeText("Code review")
        chooseProject("Globex")
        app.buttons["task-name.submit"].click()
        waitUntil("Creation in the existing project closes") { !self.element("task-name.input").exists }
        XCTAssertEqual(try fixture.projects(), [project])
        XCTAssertEqual(try fixture.tasks().map(\.projectID), [project.id, project.id])
    }

    func testATaskGoesToTheDefaultProjectChosenInSettings() throws {
        let project = try fixture.createProject("Globex")
        launch()
        openSettings()
        let picker = element("settings.default-project")
        XCTAssertTrue(picker.waitForExistence(timeout: timeout))
        XCTAssertEqual(picker.value as? String, "No project")
        picker.click()
        let item = app.menuItems[project.name].firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: timeout))
        item.click()
        waitUntil("Settings selects the project") { picker.value as? String == project.name }
        relaunch()
        openCreation()
        app.typeText("Quarterly planning")
        app.typeKey(.return, modifierFlags: [])
        waitUntil("Creation in the default project closes") { !self.element("task-name.input").exists }
        XCTAssertEqual(try fixture.tasks().map(\.projectID), [project.id])
    }

    func testARefusedProjectNameTakesTheFocusForItsCorrection() throws {
        let taken = try fixture.createProject("Globex")
        launch()
        openCreation()
        chooseProject("New project…")
        XCTAssertTrue(element("task-creation.project-name").waitForExistence(timeout: timeout))
        app.typeText(taken.name)
        replaceText(app.textFields["task-name.input"], "Quarterly planning")
        app.typeKey(.return, modifierFlags: [])
        waitForText("task-name.error", containing: "already has this name")
        // No click: the refused field alone has to have the cursor.
        app.typeKey("a", modifierFlags: .command)
        app.typeText("Initech")
        app.typeKey(.return, modifierFlags: [])
        waitUntil("The corrected dialog closes") { !self.element("task-name.input").exists }
        let project = try XCTUnwrap(fixture.projects().first { $0.id != taken.id })
        XCTAssertEqual(project.name, "Initech")
        let task = try XCTUnwrap(fixture.tasks().first)
        XCTAssertEqual(task.name, "Quarterly planning")
        XCTAssertEqual(task.projectID, project.id)
    }
}
