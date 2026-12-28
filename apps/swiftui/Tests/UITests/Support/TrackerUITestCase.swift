import AppKit
import Foundation
import XCTest

@MainActor
class TrackerUITestCase: XCTestCase {
    /// The locale the app launches with. Tests format expected dates and times in it, not in the runner's locale.
    static let appLocale = Locale(identifier: "en_US")
    var app: XCUIApplication!
    var fixture: TrackerFixture!
    var fixtureSource: TrackerFixture.Source { .local }
    let timeout: TimeInterval = 15
    var additionalLaunchArguments: [String] = []
    private var fixturePreparationStarted: TimeInterval?
    private var restoresWindowSize = false

    override func setUpWithError() throws {
        fixturePreparationStarted = ProcessInfo.processInfo.systemUptime
        continueAfterFailure = false
        fixture = try TrackerFixture(source: fixtureSource)
        app = XCUIApplication()
    }

    override func tearDownWithError() throws {
        finishFixturePreparation()
        let started = ProcessInfo.processInfo.systemUptime
        defer { recordUIPhase("teardown", since: started) }
        if (testRun?.failureCount ?? 0) + (testRun?.unexpectedExceptionCount ?? 0) > 0 {
            if let app, app.state != .notRunning {
                for window in app.windows.allElementsBoundByIndex where window.exists {
                    let screenshot = XCTAttachment(screenshot: window.screenshot())
                    screenshot.name = "Failed UI test window"
                    screenshot.lifetime = .keepAlways
                    add(screenshot)
                }
                attach(app.debugDescription, named: "Application accessibility hierarchy")
            }
            if let fixture {
                let files = (try? FileManager.default.contentsOfDirectory(at: fixture.directory,
                            includingPropertiesForKeys: nil)) ?? []
                for file in files where ["log", "json"].contains(file.pathExtension) {
                    if let data = try? Data(contentsOf: file) {
                        attach(String(decoding: data, as: UTF8.self), named: file.lastPathComponent)
                    }
                }
            }
        }
        app?.terminate()
        try fixture?.cleanup()
        app = nil
        fixture = nil
    }

    func launch() {
        finishFixturePreparation()
        let started = ProcessInfo.processInfo.systemUptime
        defer { recordUIPhase("launch-readiness", since: started) }
        // Each name needs a value. With a bare -tt-ui-testing before the others, macOS starts the app without its window.
        app.launchArguments = ["-tt-ui-testing", "YES", "-ApplePersistenceIgnoreState", "YES",
                               "-AppleLanguages", "(en)", "-AppleLocale", Self.appLocale.identifier]
            + additionalLaunchArguments
        app.launchEnvironment["TT_UI_TEST_DATABASE_PATH"] = fixture.database.path
        app.launchEnvironment["TT_UI_TEST_DEFAULTS_SUITE"] = fixture.defaultsSuite
        app.launch()
        let status = element("connection-summary.status")
        var connectionText = ""
        waitUntil("Initial connection finishes") {
            guard status.exists else { return false }
            connectionText = status.value as? String ?? status.label
            return ["Local database", "Connected", "Unavailable", "Incompatible server"].contains(connectionText)
        }
        if ["Local database", "Connected"].contains(connectionText) {
            let newTask = app.buttons["New task"]
            waitUntil("Initial application controls become available") {
                newTask.exists && newTask.isEnabled
            }
        }
    }

    func relaunch() { app.terminate(); launch() }

    /// Opens or focuses the window through the Window menu, because ⌘0 would also select the day overview.
    func showTrackerWindow() {
        app.activate()
        let windowMenu = app.menuBars.menuBarItems["Window"]
        XCTAssertTrue(windowMenu.waitForExistence(timeout: timeout))
        windowMenu.click()
        let showTracker = app.menuItems["Show Time Tracker"]
        XCTAssertTrue(showTracker.waitForExistence(timeout: timeout))
        showTracker.click()
        XCTAssertTrue(app.buttons["bulk-archive.open"].waitForExistence(timeout: timeout),
                      "The tracker window did not open.")
    }

    func element(_ identifier: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }
    func taskRow(_ task: FixtureTask) -> XCUIElement { element("task-sidebar.task.\(task.id)") }
    func select(_ task: FixtureTask) {
        let started = ProcessInfo.processInfo.systemUptime
        defer { recordUIPhase("selection", since: started) }
        let row = taskRow(task)
        XCTAssertTrue(row.waitForExistence(timeout: timeout))
        row.click()
        waitUntil("Selected task appears") {
            self.element("task-details.task.\(task.id)").exists
        }
    }
    func showTab(_ name: String) {
        let tab = element("task-sidebar.tab.\(name)")
        XCTAssertTrue(tab.waitForExistence(timeout: timeout))
        tab.click()
    }
    var historyRows: XCUIElementQuery {
        app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "worklog-history.row."))
    }
    func replaceText(_ field: XCUIElement, _ text: String) {
        XCTAssertTrue(field.waitForExistence(timeout: timeout))
        field.click()
        field.typeKey("a", modifierFlags: .command)
        field.typeText(text)
    }
    func waitUntil(_ description: String, file: StaticString = #filePath, line: UInt = #line,
                   condition: @escaping () -> Bool) {
        let expectation = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in condition() }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [expectation], timeout: timeout), .completed,
                       description, file: file, line: line)
    }
    func measureUIPhase<Result>(_ phase: String, operation: () throws -> Result) rethrows -> Result {
        let started = ProcessInfo.processInfo.systemUptime
        defer { recordUIPhase(phase, since: started) }
        return try operation()
    }
    private func finishFixturePreparation() {
        guard let started = fixturePreparationStarted else { return }
        fixturePreparationStarted = nil
        recordUIPhase("fixture-setup", since: started)
    }
    private func recordUIPhase(_ phase: String, since started: TimeInterval) {
        let testName = name.hasPrefix("-[") && name.hasSuffix("]") ? String(name.dropFirst(2).dropLast()) : name
        let event: [String: Any] = ["test": testName, "phase": phase,
                                   "seconds": ProcessInfo.processInfo.systemUptime - started]
        guard let data = try? JSONSerialization.data(withJSONObject: event, options: .sortedKeys) else { return }
        print("TT_UI_PHASE \(String(decoding: data, as: UTF8.self))")
    }
    private func attach(_ text: String, named name: String) {
        let attachment = XCTAttachment(string: text)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}

@MainActor
extension TrackerUITestCase {
    /// Found by a label that is always in the window, because a narrow toolbar moves its buttons into the overflow menu.
    var trackerWindow: XCUIElement {
        app.windows.containing(.staticText, identifier: "tracker.window.appearance").firstMatch
    }

    /// Resizes the tracker window through the app's test hook and waits until it has the width, or the screen's.
    /// macOS saves the window frame for the app, so a test that leaves the window small would start the next test
    /// small too. The teardown block restores the app's default size before the app quits.
    func resizeWindow(to size: CGSize) {
        if !restoresWindowSize {
            restoresWindowSize = true
            addTeardownBlock { @MainActor in
                guard let app = self.app, app.state == .runningForeground else { return }
                app.activate()
                self.resizeWindow(to: CGSize(width: 1100, height: 760))
            }
        }
        DistributedNotificationCenter.default().postNotificationName(
            Notification.Name("\(fixture.defaultsSuite).resize"), object: nil,
            userInfo: ["width": size.width, "height": size.height], deliverImmediately: true
        )
        let width = min(size.width, NSScreen.main?.visibleFrame.width ?? size.width)
        waitUntil("The real window reaches the requested layout width") {
            abs(self.trackerWindow.frame.width - width) <= 2
        }
    }

    /// Opens the tracker window with ⌘0, which also selects the day overview.
    func showTrackerViaShortcut() {
        app.activate()
        app.typeKey("0", modifierFlags: .command)
        XCTAssertTrue(trackerWindow.waitForExistence(timeout: timeout))
    }

    func hasKeyboardFocus(_ element: XCUIElement) -> Bool {
        element.exists && element.debugDescription.contains("Keyboard Focused")
    }

    /// Turns on "Keyboard navigation" of System Settings until the test ends, so buttons can take the keyboard focus.
    /// `scripts/run-native-ui.py` knows this key and value, to restore them after a stopped run.
    func enableButtonKeyboardNavigation() throws {
        let key = "AppleKeyboardUIMode" as CFString
        let applicationID = kCFPreferencesAnyApplication
        let user = kCFPreferencesCurrentUser
        let host = kCFPreferencesAnyHost
        XCTAssertTrue(CFPreferencesSynchronize(applicationID, user, host))
        let previous = CFPreferencesCopyValue(key, applicationID, user, host)
        let directory = fixture.directory
        let previousKeyboardAccess = try Self.keyboardAccessInFreshProcess(directory: directory)
        let notify: @MainActor () -> Void = {
            DistributedNotificationCenter.default().postNotificationName(
                Notification.Name("com.apple.KeyboardUIModeDidChange"), object: nil,
                userInfo: nil, deliverImmediately: true
            )
        }
        let restore: @MainActor () throws -> Void = {
            CFPreferencesSetValue(key, previous, applicationID, user, host)
            XCTAssertTrue(CFPreferencesSynchronize(applicationID, user, host),
                          "Restore the original system keyboard-navigation preference.")
            notify()
            let restored = CFPreferencesCopyValue(key, applicationID, user, host)
            if let previous {
                XCTAssertNotNil(restored)
                if let restored { XCTAssertTrue(CFEqual(previous, restored)) }
            } else {
                XCTAssertNil(restored)
            }
            XCTAssertEqual(try Self.keyboardAccessInFreshProcess(directory: directory), previousKeyboardAccess,
                           "A fresh AppKit process reads the original keyboard-navigation mode.")
        }
        addTeardownBlock { try await restore() }
        CFPreferencesSetValue(key, NSNumber(value: 3), applicationID, user, host)
        XCTAssertTrue(CFPreferencesSynchronize(applicationID, user, host))
        notify()
        let mode = CFPreferencesCopyValue(key, applicationID, user, host) as? NSNumber
        XCTAssertEqual(mode?.intValue, 3)
        XCTAssertTrue(try Self.keyboardAccessInFreshProcess(directory: directory),
                      "A fresh AppKit process reads enabled button navigation.")
        waitUntil("AppKit enables keyboard navigation through buttons") {
            _ = CFPreferencesAppSynchronize(kCFPreferencesCurrentApplication)
            return NSApplication.shared.isFullKeyboardAccessEnabled
        }
    }

    private static func keyboardAccessInFreshProcess(directory: URL) throws -> Bool {
        // The UI test runner can retain its previous AppKit keyboard-navigation mode.
        let marker = "time-tracker-keyboard-access="
        let source = "import AppKit\nprint(\"\(marker)\" + (NSApplication.shared.isFullKeyboardAccessEnabled ? \"1\" : \"0\"))\n"
        let log = directory.appendingPathComponent("keyboard-\(UUID().uuidString).log")
        let child = try ManagedProcess(executable: URL(fileURLWithPath: "/usr/bin/xcrun"),
                                       arguments: ["swift", "-e", source], log: log)
        defer { child.stop() }
        let output = String(decoding: try child.wait(seconds: 45), as: UTF8.self)
        let values = output.split(separator: "\n").filter { $0.hasPrefix(marker) }.map(String.init)
        guard values.count == 1 else {
            throw FixtureError("AppKit did not report its keyboard-navigation mode. See \(log.lastPathComponent).")
        }
        switch values[0] {
        case "\(marker)1": return true
        case "\(marker)0": return false
        default: throw FixtureError("AppKit reported an invalid keyboard-navigation mode. See \(log.lastPathComponent).")
        }
    }
}
