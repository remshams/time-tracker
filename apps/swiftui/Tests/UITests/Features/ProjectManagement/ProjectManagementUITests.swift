import XCTest

class ProjectManagementUITests: TrackerUITestCase {
    func testProjectsAreAddedAndRenamedAndATakenNameShowsItsError() throws {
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

        app.typeText("globex")
        app.buttons["projects.add"].click()
        waitForText("projects.add-error", containing: "already has this name")
        XCTAssertEqual(try fixture.projects(), [globex])

        element("projects.rename.\(globex.id)").click()
        replaceText(app.textFields["projects.changed-name"], "Discarded")
        app.typeKey(.escape, modifierFlags: [])
        waitUntil("Escape leaves only the rename") { !self.element("projects.changed-name").exists }
        XCTAssertTrue(element("projects.done").exists)
        element("projects.rename.\(globex.id)").click()
        replaceText(app.textFields["projects.changed-name"], "Globex Europe")
        app.typeKey(.return, modifierFlags: [])
        waitUntil("The rename is saved") { !self.element("projects.changed-name").exists }
        waitForText("projects.name.\(globex.id)", containing: "Globex Europe")
        XCTAssertEqual(try fixture.projects().map(\.name), ["Globex Europe"])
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

final class ServerProjectManagementUITests: ProjectManagementUITests {
    override var fixtureSource: TrackerFixture.Source { .server }
}
