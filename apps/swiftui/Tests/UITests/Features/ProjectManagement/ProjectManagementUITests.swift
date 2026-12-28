import XCTest

final class ProjectManagementUITests: TrackerUITestCase {
    /// Replaces the text of the field that has the cursor.
    private func typeOverFocusedText(_ text: String) {
        app.typeKey("a", modifierFlags: .command)
        app.typeText(text)
    }

    func testProjectsAreAddedAndRenamedAndEscapeLeavesTheRenameFirst() throws {
        launch()
        app.buttons["projects.open"].click()
        XCTAssertTrue(element("projects.empty").waitForExistence(timeout: timeout))
        app.typeText("Globex")
        app.typeKey(.return, modifierFlags: [])
        waitUntil("The added project is listed and the field is empty") {
            !self.element("projects.empty").exists
                && self.app.textFields["projects.new-name"].value as? String == ""
        }
        let globex = try XCTUnwrap(fixture.projects().first)
        XCTAssertEqual(globex.name, "Globex")
        waitForText("projects.count.\(globex.id)", containing: "0 tasks")
        app.typeText("Initech")
        app.typeKey(.return, modifierFlags: [])
        waitUntil("The second project is saved") { (try? self.fixture.projects().count) == 2 }
        let initech = try XCTUnwrap(fixture.projects().first { $0.name == "Initech" })
        // The pencils are disabled until the row shows.
        waitForText("projects.count.\(initech.id)", containing: "0 tasks")

        element("projects.rename.\(globex.id)").click()
        XCTAssertTrue(app.textFields["projects.changed-name"].waitForExistence(timeout: timeout))
        // No click into the field: the pencil alone has to put the cursor there.
        typeOverFocusedText("Discarded")
        waitUntil("The typed text replaces the name in the rename field") {
            self.app.textFields["projects.changed-name"].value as? String == "Discarded"
        }
        app.typeKey(.escape, modifierFlags: [])
        waitUntil("Escape leaves only the rename") { !self.element("projects.changed-name").exists }
        XCTAssertTrue(element("projects.done").exists)
        element("projects.rename.\(globex.id)").click()
        XCTAssertTrue(app.textFields["projects.changed-name"].waitForExistence(timeout: timeout))
        // The other project's rename is open and has the cursor.
        element("projects.rename.\(initech.id)").click()
        waitUntil("The rename moves to the other project") {
            self.app.textFields["projects.changed-name"].value as? String == "Initech"
        }
        typeOverFocusedText("Initech Europe")
        app.typeKey(.return, modifierFlags: [])
        waitUntil("The rename is saved") { !self.element("projects.changed-name").exists }
        waitForText("projects.name.\(initech.id)", containing: "Initech Europe")
        XCTAssertEqual(try fixture.projects().map(\.name).sorted(), ["Globex", "Initech Europe"])
        app.typeKey(.escape, modifierFlags: [])
        waitUntil("Escape closes the dialog") { !self.element("projects.done").exists }
    }

    func testARefusedRenameAtTheEndOfALongListShowsItsError() throws {
        let projects = try (1...7).map { try fixture.createProject("Project \($0)") }
        let last = try XCTUnwrap(projects.last)
        launch()
        app.buttons["projects.open"].click()
        let rename = element("projects.rename.\(last.id)")
        XCTAssertTrue(rename.waitForExistence(timeout: timeout))
        app.sheets.scrollViews.firstMatch.scroll(byDeltaX: 0, deltaY: -400)
        waitUntil("The last project is scrolled into view") { rename.isHittable }
        rename.click()
        replaceText(app.textFields["projects.changed-name"], "Project 1")
        app.typeKey(.return, modifierFlags: [])
        waitForText("projects.rename-error", containing: "already has this name")
        let footer = app.buttons["projects.done"]
        // The list ends 32 points above the button, at the two paddings around the divider.
        waitUntil("The error is above the end of the list") {
            self.element("projects.rename-error").frame.maxY <= footer.frame.minY - 32
        }
        XCTAssertEqual(try fixture.projects().count, 7)
    }
}
