import XCTest

@MainActor
extension TrackerUITestCase {
    func openConnectionSettings() {
        app.activate()
        app.typeKey(",", modifierFlags: .command)
        XCTAssertTrue(element("connection.mode").waitForExistence(timeout: timeout))
    }

    func chooseConnection(_ label: String, endpoint: String? = nil) {
        let picker = element("connection.mode")
        picker.click()
        let item = app.menuItems[label].firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: timeout))
        item.click()
        if let endpoint { replaceText(app.textFields["connection.server-url"], endpoint) }
    }

    func closeConnectionSettings() {
        let settings = app.windows.containing(.any, identifier: "connection.mode").firstMatch
        settings.buttons[XCUIIdentifierCloseWindow].click()
        waitUntil("Settings closes") { !self.element("connection.mode").exists }
        showTrackerWindow()
    }

    func assertConnectionStatus(_ text: String) {
        waitUntil("Connection displays \(text)") {
            let status = self.element("connection-summary.status")
            return status.exists && (status.label == text || status.value as? String == text)
        }
    }

    func elementText(_ identifier: String) -> String {
        let target = element(identifier)
        return target.value as? String ?? target.label
    }
}

@MainActor
extension TrackerUITestCase {
    func openSettings() {
        app.activate()
        app.typeKey(",", modifierFlags: .command)
        XCTAssertTrue(element("menu.show-daily-total").waitForExistence(timeout: timeout))
    }

    /// Chooses `title` in the picker `identifier` of the open Settings window.
    func chooseSetting(_ title: String, in identifier: String) {
        let picker = element(identifier)
        picker.click()
        let item = app.menuItems[title].firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: timeout))
        item.click()
        waitUntil("Settings selects \(title)") { picker.value as? String == title }
    }
}
