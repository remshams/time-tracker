import XCTest

final class TaskCreationUITests: TrackerUITestCase {
    func testToolbarCreationTrimsNameAndPersistsAcrossRelaunch() throws {
        launch()
        openCreation()
        app.textFields["task-name.input"].typeText(" New implementation ")
        XCTAssertEqual(app.textFields["task-name.input"].value as? String, " New implementation ")
        app.buttons["task-name.submit"].click()
        waitUntil("Creation sheet closes") { !self.element("task-name.input").exists }
        let created = try XCTUnwrap(fixture.tasks().first)
        XCTAssertEqual(created.name, "New implementation")
        select(created)
        relaunch()
        select(created)
        XCTAssertEqual(taskDetailsNameText, created.name)
    }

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
}

