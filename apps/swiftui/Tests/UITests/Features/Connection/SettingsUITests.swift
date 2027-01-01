import XCTest

@MainActor
final class SettingsUITests: TrackerUITestCase {
    func testMenuTotalAndAutomaticPausePreferencesApplyAndPersist() throws {
        _ = try fixture.create("Settings task")
        launch()
        openSettings()
        let total = element("menu.show-daily-total")
        let pause = element("tracking.pause-on-lock")
        XCTAssertEqual((total.value as? NSNumber)?.boolValue, true)
        XCTAssertEqual((pause.value as? NSNumber)?.boolValue, false)
        total.click()
        pause.click()
        waitUntil("The status item removes its total immediately") { self.statusButton.value as? String == "" }
        relaunch()
        openSettings()
        XCTAssertEqual((element("menu.show-daily-total").value as? NSNumber)?.boolValue, false)
        XCTAssertEqual((element("tracking.pause-on-lock").value as? NSNumber)?.boolValue, true)
        element("menu.show-daily-total").click()
        waitUntil("The status item restores its total immediately") { self.statusButton.value as? String != "" }
    }

    func testShortcutRecordingCancelSaveRelaunchAndRestore() throws {
        launch()
        openSettings()
        let recorder = element("global-shortcut.open-menu")
        XCTAssertEqual(recorder.value as? String, "⌃⌥T")
        recorder.click()
        XCTAssertEqual(recorder.value as? String, "Press shortcut...")
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertEqual(recorder.value as? String, "⌃⌥T")
        recorder.click()
        app.typeKey("y", modifierFlags: [.control, .option])
        waitUntil("The shortcut records its new keys") { recorder.value as? String == "⌃⌥Y" }
        relaunch()
        app.typeKey("y", modifierFlags: [.control, .option])
        XCTAssertTrue(app.menuItems["Open Time Tracker"].waitForExistence(timeout: timeout))
        dismissStatusMenu()
        openSettings()
        XCTAssertEqual(element("global-shortcut.open-menu").value as? String, "⌃⌥Y")
        element("global-shortcut.restore").click()
        XCTAssertEqual(element("global-shortcut.open-menu").value as? String, "⌃⌥T")
        openStatusMenu()
        dismissStatusMenu()
    }

    func testAClickElsewhereOrClosingSettingsEndsTheShortcutRecording() throws {
        launch()
        openSettings()
        let recorder = element("global-shortcut.open-menu")
        recorder.click()
        XCTAssertEqual(recorder.value as? String, "Press shortcut...")
        element("menu.show-daily-total").click()
        waitUntil("A click on a switch ends the recording") { recorder.value as? String == "⌃⌥T" }
        recorder.click()
        XCTAssertEqual(recorder.value as? String, "Press shortcut...")
        app.menuBars.menuBarItems["File"].click()
        waitUntil("Opening a menu ends the recording") { recorder.value as? String == "⌃⌥T" }
        app.typeKey(.escape, modifierFlags: [])
        waitUntil("The File menu closes") { !self.app.menuItems["Close"].isHittable }
        recorder.click()
        XCTAssertEqual(recorder.value as? String, "Press shortcut...")
        XCUIApplication(bundleIdentifier: "com.apple.finder").activate()
        waitUntil("Finder comes to the front") { self.app.state == .runningBackground }
        app.activate()
        waitUntil("Switching to another app ends the recording") { recorder.value as? String == "⌃⌥T" }
        recorder.click()
        XCTAssertEqual(recorder.value as? String, "Press shortcut...")
        app.windows.containing(.any, identifier: "connection.mode").firstMatch.buttons[XCUIIdentifierCloseWindow].click()
        waitUntil("Settings closes") { !recorder.exists }
        openSettings()
        XCTAssertEqual(element("global-shortcut.open-menu").value as? String, "⌃⌥T")
    }

    func testShortcutRegistrationConflictKeepsPreviousBinding() throws {
        app.launchEnvironment["TT_UI_TEST_CONFLICT_KEY"] = "y"
        launch()
        openSettings()
        element("global-shortcut.open-menu").click()
        app.typeKey("y", modifierFlags: [.control, .option])
        XCTAssertTrue(element("global-shortcut.error").waitForExistence(timeout: timeout))
        XCTAssertEqual(element("global-shortcut.open-menu").value as? String, "⌃⌥T")
        openStatusMenu()
        dismissStatusMenu()
    }

    func testQuickTrackRegistrationErrorSurvivesTheMenuAndOtherChanges() throws {
        // Every registration of a Space shortcut fails, including the Quick Track default at launch.
        app.launchEnvironment["TT_UI_TEST_CONFLICT_KEY"] = " "
        launch()
        openSettings()
        let error = element("global-shortcut.error")
        XCTAssertTrue(error.waitForExistence(timeout: timeout), "The failed Quick Track hotkey shows an error.")
        openStatusMenu()
        dismissStatusMenu()
        openSettings()
        XCTAssertTrue(error.waitForExistence(timeout: timeout), "Closing the menu keeps the Quick Track error.")
        app.typeKey("w", modifierFlags: .command)
        waitUntil("Settings closes") { !error.exists }
        openSettings()
        XCTAssertTrue(error.waitForExistence(timeout: timeout), "Opening Settings again keeps the Quick Track error.")
        let openMenu = element("global-shortcut.open-menu")
        openMenu.click()
        app.typeKey("y", modifierFlags: [.control, .option])
        waitUntil("Open menu records its new keys") { openMenu.value as? String == "⌃⌥Y" }
        XCTAssertTrue(error.exists, "The Quick Track error stays while its hotkey still fails.")
        element("global-shortcut.restore").click()
        waitUntil("Restoring the defaults resets Open menu") { openMenu.value as? String == "⌃⌥T" }
    }

    func testQuickTrackShortcutRecordsSpaceAndRestoresItsDefault() throws {
        launch()
        openSettings()
        let recorder = element("global-shortcut.quick-track")
        XCTAssertEqual(recorder.value as? String, "⌃⌥Space")
        XCTAssertEqual(element("global-shortcut.open-menu").value as? String, "⌃⌥T")
        recorder.click()
        app.typeKey("q", modifierFlags: [.control, .option])
        waitUntil("The Quick Track shortcut records its new keys") { recorder.value as? String == "⌃⌥Q" }
        recorder.click()
        // ⌃⌥⇧Space has no system binding; ⌘⌥Space opens a Finder search window.
        app.typeKey(" ", modifierFlags: [.control, .option, .shift])
        waitUntil("The Quick Track shortcut records Space") { recorder.value as? String == "⌃⌥⇧Space" }
        XCTAssertEqual(element("global-shortcut.open-menu").value as? String, "⌃⌥T")
        relaunch()
        openSettings()
        XCTAssertEqual(element("global-shortcut.quick-track").value as? String, "⌃⌥⇧Space")
        element("global-shortcut.restore").click()
        XCTAssertEqual(element("global-shortcut.quick-track").value as? String, "⌃⌥Space")
        XCTAssertEqual(element("global-shortcut.open-menu").value as? String, "⌃⌥T")
        openStatusMenu()
        dismissStatusMenu()
    }

    func testQuickTrackShortcutRejectsTheOpenMenuShortcut() throws {
        launch()
        openSettings()
        element("global-shortcut.quick-track").click()
        app.typeKey("t", modifierFlags: [.control, .option])
        let error = element("global-shortcut.error")
        XCTAssertTrue(error.waitForExistence(timeout: timeout))
        XCTAssertTrue(
            (error.value as? String ?? error.label).contains("Open Quick Track and Open menu use the same shortcut"))
        XCTAssertEqual(element("global-shortcut.quick-track").value as? String, "⌃⌥Space")
        XCTAssertEqual(element("global-shortcut.open-menu").value as? String, "⌃⌥T")
        app.typeKey("w", modifierFlags: .command)
        waitUntil("Settings closes") { !error.exists }
        openSettings()
        XCTAssertTrue(element("global-shortcut.quick-track").exists)
        XCTAssertFalse(error.exists, "Settings opens without the error of an earlier try.")
    }

    func testShortcutsStopAtOnceWhenTheKeyboardLayoutLacksTheirKeys() throws {
        try restoreKeyboardLayoutsAfterTest()
        try selectKeyboardLayout(.us)
        launch()
        openSettings()
        recordShortcuts(openMenu: "\\", quickTrack: "]")
        let error = element("global-shortcut.error")
        XCTAssertFalse(error.exists)
        assertShortcutsWork(openMenu: "\\", quickTrack: "]")

        // The keys that type \ and ] in the US layout type # and + in the German one.
        try selectKeyboardLayout(.german)
        waitUntil("Settings reports both unavailable keys") {
            guard error.exists else { return false }
            let message = error.value as? String ?? error.label
            return ["\\", "]"].allSatisfy { message.contains("The key \($0) is unavailable") }
        }
        assertShortcutsDoNothing(openMenu: "#", quickTrack: "+", "before the menu opened in the German layout")
        statusButton.rightClick()
        XCTAssertTrue(app.menuItems["Open Time Tracker"].waitForExistence(timeout: timeout))
        dismissStatusMenu()
        assertShortcutsDoNothing(openMenu: "#", quickTrack: "+", "after the menu closed in the German layout")
        XCTAssertTrue(error.exists, "Closing the menu keeps the error.")

        try selectKeyboardLayout(.us)
        waitUntil("The error disappears in the US layout") { !error.exists }
        assertShortcutsWork(openMenu: "\\", quickTrack: "]")

        // The same key presses work once recorded in the German layout, so the checks above did press the keys.
        try selectKeyboardLayout(.german)
        waitUntil("The error returns in the German layout") { error.exists }
        recordShortcuts(openMenu: "#", quickTrack: "+")
        assertShortcutsWork(openMenu: "#", quickTrack: "+")
    }

    func testShortcutsKeepWorkingWhenTheKeyboardLayoutSwapsTheirKeys() throws {
        try restoreKeyboardLayoutsAfterTest()
        try selectKeyboardLayout(.us)
        launch()
        openSettings()
        recordShortcuts(openMenu: "y", quickTrack: "z")

        // Each shortcut now needs the key that the other one had in the US layout.
        try selectKeyboardLayout(.german)
        // fixed-wait: nothing on screen tells when the app has moved the shortcuts.
        XCTAssertFalse(element("global-shortcut.error").waitForExistence(timeout: 2), "Both keys can be registered.")
        assertShortcutsWork(openMenu: "y", quickTrack: "z")
    }

    func testRestoringDefaultsWorksWhenQuickTrackHasTheDefaultOfOpenMenu() throws {
        launch()
        openSettings()
        recordShortcuts(openMenu: "y", quickTrack: "t")
        element("global-shortcut.restore").click()
        waitUntil("Open menu has its default again") {
            self.element("global-shortcut.open-menu").value as? String == "⌃⌥T"
        }
        XCTAssertEqual(element("global-shortcut.quick-track").value as? String, "⌃⌥Space")
        XCTAssertFalse(element("global-shortcut.error").exists)
        assertShortcutsWork(openMenu: "t", quickTrack: " ")
    }

    private func recordShortcuts(openMenu: String, quickTrack: String) {
        for (identifier, key) in [("open-menu", openMenu), ("quick-track", quickTrack)] {
            let recorder = element("global-shortcut.\(identifier)")
            recorder.click()
            app.typeKey(key, modifierFlags: [.control, .option])
            waitUntil("\(identifier) records \(key)") { recorder.value as? String == "⌃⌥\(key.uppercased())" }
        }
    }

    private func assertShortcutsWork(openMenu: String, quickTrack: String) {
        app.typeKey(openMenu, modifierFlags: [.control, .option])
        XCTAssertTrue(app.menuItems["Open Time Tracker"].waitForExistence(timeout: timeout),
                      "⌃⌥\(openMenu) opens the menu.")
        dismissStatusMenu()
        app.typeKey(quickTrack, modifierFlags: [.control, .option])
        XCTAssertTrue(quickTrackSearch.waitForExistence(timeout: timeout), "⌃⌥\(quickTrack) opens Quick Track.")
        app.typeKey(quickTrack, modifierFlags: [.control, .option])
        waitForQuickTrackToClose()
    }

    private func assertShortcutsDoNothing(openMenu: String, quickTrack: String, _ step: String) {
        app.typeKey(openMenu, modifierFlags: [.control, .option])
        // fixed-wait: both shortcuts are off, so no later key shows when macOS has handled this one.
        XCTAssertFalse(app.menuItems["Open Time Tracker"].waitForExistence(timeout: 2),
                       "The Open menu key does nothing \(step).")
        app.typeKey(quickTrack, modifierFlags: [.control, .option])
        // fixed-wait: no later key shows when macOS has handled this one either.
        XCTAssertFalse(quickTrackSearch.waitForExistence(timeout: 2), "The Quick Track key does nothing \(step).")
    }
}
