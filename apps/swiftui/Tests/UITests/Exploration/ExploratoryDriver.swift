import AppKit
import XCTest

/// The UI half of apps/swiftui/explore/explore.py: it launches the app and runs one command at a time until the
/// session ends. It has no assertions of its own and skips itself unless explore.py starts it.
///
/// explore.py writes `command-<n>.json` into the session folder and the driver answers with `answer-<n>.json`. The
/// file `end` ends the session. Finding elements, the test data and the server are explore.py's job, so this class only
/// reads the screen and sends input.
@MainActor
final class ExploratoryDriver: XCTestCase {
    private struct Session: Decodable {
        let database: String
        let suite: String
        let appearance: String?
        /// Seconds since 1970 after which the driver quits the app by itself.
        let deadline: Double
        /// The process that holds the screen lock. The app must not stay on the screen without it.
        let supervisor: Int32
    }

    private struct Command: Decodable {
        let action: String
        var key: String?
        var modifiers: [String]?
        var text: String?
        var path: String?
        var button: String?
        var count: Int?
        var x: Double?
        var y: Double?
        var deltaX: Double?
        var deltaY: Double?
    }

    private static let defaultWindowSize = CGSize(width: 1100, height: 760)
    private let app = XCUIApplication()
    private let finder = XCUIApplication(bundleIdentifier: "com.apple.finder")
    private var folder = URL(fileURLWithPath: "/")
    private var session: Session!
    private var clipboard: [[(NSPasteboard.PasteboardType, Data)]] = []
    private var clipboardCount = 0
    private var resized = false
    /// What XCTest reported during the current command. A failed command must not end the session.
    nonisolated(unsafe) private var issues: [String] = []

    nonisolated override func record(_ issue: XCTIssue) {
        issues.append(issue.compactDescription)
    }

    func testDriveSession() throws {
        let environment = ProcessInfo.processInfo.environment
        guard let path = environment["TT_EXPLORE_SESSION"] else {
            throw XCTSkip("Only apps/swiftui/explore/explore.py runs this driver.")
        }
        continueAfterFailure = true
        folder = URL(fileURLWithPath: path, isDirectory: true)
        session = try JSONDecoder().decode(Session.self, from: Data(contentsOf: folder.appending(path: "driver.json")))
        saveClipboard()
        defer {
            restoreWindowSize()
            app.terminate()
            restoreClipboard()
        }
        try serveCommands()
    }

    private func serveCommands() throws {
        var number = 1
        let end = folder.appending(path: "end").path
        while Date().timeIntervalSince1970 < session.deadline, kill(session.supervisor, 0) == 0,
              !FileManager.default.fileExists(atPath: end) {
            let file = folder.appending(path: "command-\(number).json")
            guard let data = try? Data(contentsOf: file) else {
                RunLoop.current.run(until: Date().addingTimeInterval(0.02))
                continue
            }
            issues = []
            var answer: [String: Any]
            do {
                answer = ["result": try run(JSONDecoder().decode(Command.self, from: data))]
            } catch {
                answer = ["error": error.localizedDescription]
            }
            if !issues.isEmpty { answer = ["error": issues.joined(separator: "\n")] }
            try JSONSerialization.data(withJSONObject: answer)
                .write(to: folder.appending(path: "answer-\(number).json"), options: .atomic)
            number += 1
        }
    }

    private func run(_ command: Command) throws -> Any {
        if !["launch", "terminate", "clipboard"].contains(command.action), app.state == .notRunning {
            throw FixtureError("The app isn't running. If you didn't quit it, it crashed: see `log`.")
        }
        switch command.action {
        case "launch": launch()
        case "terminate": app.terminate()
        case "tree": return describe(try app.snapshot(), focus: keyboardFocus())
        case "click": try click(command)
        case "hover": try point(command.x, command.y).hover()
        case "scroll":
            try point(command.x, command.y).scroll(byDeltaX: command.deltaX ?? 0, deltaY: command.deltaY ?? 0)
        case "key": try press(command)
        case "type": type(command.text ?? "")
        case "screenshot": try screenshot(to: command.path ?? "")
        case "resize": resize(to: CGSize(width: command.x ?? 0, height: command.y ?? 0))
        case "front": (command.text == "finder" ? finder : app).activate()
        case "clipboard": return try copiedText()
        default: throw FixtureError("Unknown action \(command.action).")
        }
        return isInFront ? "app in front" : "app in the background"
    }

    // MARK: - App

    private var isInFront: Bool { app.state == .runningForeground }

    /// Launches as TrackerUITestCase does, with the data and preferences that explore.py prepared.
    private func launch() {
        app.launchArguments = ["-tt-ui-testing", "-ApplePersistenceIgnoreState", "YES",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launchEnvironment["TT_UI_TEST_DATABASE_PATH"] = session.database
        app.launchEnvironment["TT_UI_TEST_DEFAULTS_SUITE"] = session.suite
        if let appearance = session.appearance { app.launchEnvironment["TT_UI_TEST_APPEARANCE"] = appearance }
        app.launch()
        app.activate()
        // ⌘0 would also select the day overview.
        app.menuBars.menuBarItems["Window"].click()
        app.menuItems["Show Time Tracker"].click()
        _ = app.buttons["bulk-archive.open"].waitForExistence(timeout: 10)
    }

    /// Resizes the tracker window through the app's test hook, as TrackerUITestCase does.
    private func resize(to size: CGSize) {
        resized = true
        DistributedNotificationCenter.default().postNotificationName(
            Notification.Name("\(session.suite).resize"), object: nil,
            userInfo: ["width": size.width, "height": size.height], deliverImmediately: true)
        RunLoop.current.run(until: Date().addingTimeInterval(0.5))
    }

    /// macOS saves the window frame for the app, so a small window would start the next UI test small too.
    private func restoreWindowSize() {
        guard resized, app.state != .notRunning else { return }
        app.activate()
        resize(to: Self.defaultWindowSize)
    }

    // MARK: - Reading

    private func describe(_ element: any XCUIElementSnapshot, focus: (any XCUIElementSnapshot)?) -> [String: Any] {
        let frame = element.frame
        var node: [String: Any] = [
            "type": element.elementType.rawValue, "id": element.identifier, "label": element.label,
            "title": element.title, "enabled": element.isEnabled, "selected": element.isSelected,
            "children": element.children.map { describe($0, focus: focus) }
        ]
        if let value = element.value { node["value"] = "\(value)" }
        if let placeholder = element.placeholderValue { node["placeholder"] = placeholder }
        if let focus, element.elementType == focus.elementType, element.identifier == focus.identifier,
           frame == focus.frame {
            node["focused"] = true
        }
        // A closed menu's items have an infinite or empty frame, which JSON can't hold.
        if !frame.isNull, !frame.isInfinite, frame.width > 0, frame.height > 0 {
            node["frame"] = [frame.minX, frame.minY, frame.width, frame.height]
        }
        return node
    }

    /// The element that gets the keys. The app's snapshot doesn't say which one it is, but a query finds it.
    private func keyboardFocus() -> (any XCUIElementSnapshot)? {
        let focused = app.descendants(matching: .any).matching(NSPredicate(format: "hasKeyboardFocus == true")).firstMatch
        return focused.exists ? try? focused.snapshot() : nil
    }

    /// Writes the app's windows, open menus and status item at their places on a gray canvas. The rest of the desktop
    /// never reaches the file. Another app's window in front of one of them does show.
    private func screenshot(to path: String) throws {
        guard let screen = NSScreen.screens.first else { throw FixtureError("This Mac has no screen.") }
        let snapshot = try app.snapshot()
        let image = XCUIScreen.main.screenshot().image
        let visible = CGRect(origin: .zero, size: screen.frame.size)
        let frames = shownFrames(snapshot).map { $0.intersection(visible) }.filter { !$0.isEmpty }
        guard let bounds = frames.reduce(nil, { (union: CGRect?, frame) in union?.union(frame) ?? frame }),
              let source = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            throw FixtureError("The app shows no window or menu.")
        }
        let scale = CGFloat(source.width) / visible.width
        guard let context = CGContext(
            data: nil, width: Int(bounds.width * scale), height: Int(bounds.height * scale), bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw FixtureError("Could not draw the screenshot.")
        }
        context.setFillColor(gray: 0.5, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: context.width, height: context.height))
        for frame in frames {
            let pixels = CGRect(x: frame.minX * scale, y: frame.minY * scale,
                                width: frame.width * scale, height: frame.height * scale).integral
            guard let part = source.cropping(to: pixels) else { continue }
            context.draw(part, in: CGRect(x: pixels.minX - bounds.minX * scale,
                                          y: bounds.maxY * scale - pixels.maxY,
                                          width: pixels.width, height: pixels.height))
        }
        guard let result = context.makeImage(),
              let png = NSBitmapImageRep(cgImage: result).representation(using: .png, properties: [:]) else {
            throw FixtureError("Could not encode the screenshot.")
        }
        try png.write(to: URL(fileURLWithPath: path))
    }

    private func shownFrames(_ element: any XCUIElementSnapshot) -> [CGRect] {
        let shown: Set<XCUIElement.ElementType> = [.window, .sheet, .dialog, .popover, .menu, .statusItem]
        let own = shown.contains(element.elementType) && !element.frame.isInfinite ? [element.frame] : []
        return own + element.children.flatMap(shownFrames)
    }

    // MARK: - Input

    /// Input goes through the app in front. XCUITest would bring Time Tracker forward otherwise, which hides how global
    /// shortcuts behave over another app.
    private var front: XCUIApplication { isInFront ? app : finder }

    private func point(_ x: Double?, _ y: Double?) throws -> XCUICoordinate {
        guard let x, let y else { throw FixtureError("The command needs a point.") }
        // The app itself has an infinite frame, so points count from the menu bar. Taking it from the app in front keeps
        // XCUITest from bringing Time Tracker forward for the click.
        let origin = front.menuBars.firstMatch.coordinate(withNormalizedOffset: .zero)
        let start = origin.screenPoint
        guard start.x.isFinite, start.y.isFinite else { throw FixtureError("The app in front has no menu bar.") }
        return origin.withOffset(CGVector(dx: x - start.x, dy: y - start.y))
    }

    private func click(_ command: Command) throws {
        let target = try point(command.x, command.y)
        let modifiers = try flags(command.modifiers)
        XCUIElement.perform(withKeyModifiers: modifiers) {
            if command.button == "right" { target.rightClick() }
            else if command.count == 2 { target.doubleClick() }
            else { target.click() }
        }
    }

    private func press(_ command: Command) throws {
        let name = command.key ?? ""
        let modifiers = try flags(command.modifiers)
        if let key = Self.keys[name] { front.typeKey(key, modifierFlags: modifiers) }
        else if name.count == 1 { front.typeKey(name, modifierFlags: modifiers) }
        else { throw FixtureError("Unknown key \(name). Use one character or: \(Self.keys.keys.sorted()).") }
    }

    private func type(_ text: String) {
        if isInFront { app.typeText(text) }
        // typeText through Finder times out, single keys reach the key window.
        else { for character in text { finder.typeKey(String(character), modifierFlags: []) } }
    }

    private func flags(_ names: [String]?) throws -> XCUIElement.KeyModifierFlags {
        try (names ?? []).reduce(into: []) { flags, name in
            switch name {
            case "cmd": flags.insert(.command)
            case "ctrl": flags.insert(.control)
            case "alt": flags.insert(.option)
            case "shift": flags.insert(.shift)
            default: throw FixtureError("Unknown modifier \(name). Use cmd, ctrl, alt or shift.")
            }
        }
    }

    private static let keys: [String: XCUIKeyboardKey] = [
        "return": .return, "escape": .escape, "tab": .tab, "space": .space, "backspace": .delete,
        "delete": .forwardDelete, "up": .upArrow, "down": .downArrow, "left": .leftArrow, "right": .rightArrow,
        "home": .home, "end": .end, "pageup": .pageUp, "pagedown": .pageDown
    ]

    // MARK: - Clipboard

    private func saveClipboard() {
        clipboard = (NSPasteboard.general.pasteboardItems ?? []).map { item in
            item.types.compactMap { type in item.data(forType: type).map { (type, $0) } }
        }
        clipboardCount = NSPasteboard.general.changeCount
    }

    private func copiedText() throws -> String {
        // What was there before the session belongs to somebody else.
        guard NSPasteboard.general.changeCount != clipboardCount else {
            throw FixtureError("Nothing was copied in this session.")
        }
        return NSPasteboard.general.string(forType: .string) ?? ""
    }

    private func restoreClipboard() {
        guard NSPasteboard.general.changeCount != clipboardCount else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects(clipboard.map { values in
            let item = NSPasteboardItem()
            for (type, data) in values { item.setData(data, forType: type) }
            return item
        })
    }
}
