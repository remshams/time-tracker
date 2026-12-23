import XCTest

@MainActor
extension TrackerUITestCase {
    func openCreation() {
        let button = app.buttons["New task"]
        waitUntil("Creation becomes available") { button.exists && button.isEnabled }
        button.click()
        XCTAssertTrue(element("task-name.input").waitForExistence(timeout: timeout))
    }

    /// Chooses `title` in the New task dialog's project menu.
    func chooseProject(_ title: String) {
        app.popUpButtons["task-creation.project"].click()
        let item = app.popUpButtons["task-creation.project"].menuItems[title]
        XCTAssertTrue(item.waitForExistence(timeout: timeout))
        item.click()
    }
}
