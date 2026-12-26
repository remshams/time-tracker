import AppKit
import XCTest

@MainActor
struct Input {
    let target: Target
    let finder = XCUIApplication(bundleIdentifier: Self.finderID)

    /// Input goes through the app in front. XCTest would bring the tested app forward otherwise, which hides how its
    /// global shortcuts behave over another app.
    private var front: XCUIApplication { target.isInFront ? target.app : finder }

    /// After each press and each release, XCTest waits up to 5 seconds until the app it sent them to confirms them. While
    /// another app is in front, that is Finder, and it never confirms what the tested app takes, such as a global
    /// shortcut. This changes the 5 seconds through a setting that Apple doesn't document. If an Xcode lacks it, input
    /// still works, with the long wait. The setting holds for the app in front too: after 0.2 seconds, XCTest goes on
    /// without an error, and the events stay in order.
    static func shortenConfirmation() {
        let setter = NSSelectorFromString("setImplicitEventConfirmationIntervalForCurrentContext:")
        guard let sessions = NSClassFromString("XCTRunnerDaemonSession") as? NSObject.Type,
            sessions.responds(to: NSSelectorFromString("sharedSession")),
            let session = sessions.value(forKey: "sharedSession") as? NSObject, session.responds(to: setter)
        else {
            print("This Xcode can't shorten the wait for the confirmation of input. Input over another app is slow.")
            return
        }
        session.setValue(0.2, forKey: "implicitEventConfirmationIntervalForCurrentContext")
    }

    // MARK: - Pointer

    func point(_ x: Double?, _ y: Double?) throws -> XCUICoordinate {
        guard let x, let y else { throw DriverError("The command needs a point.") }
        try checkReceiver(of: CGPoint(x: x, y: y))
        // The app itself has an infinite frame, so points count from the menu bar. Taking it from the app in front
        // keeps XCTest from bringing the tested app forward for the click.
        let origin = front.menuBars.firstMatch.coordinate(withNormalizedOffset: .zero)
        let start = origin.screenPoint
        guard start.x.isFinite, start.y.isFinite else { throw DriverError("The app in front has no menu bar.") }
        return origin.withOffset(CGVector(dx: x - start.x, dy: y - start.y))
    }

    /// Refuses a point where another app would get the input, such as the installed copy of the tested one. Only
    /// Finder's windows may, because a click on the desktop is a way to leave the tested app.
    private func checkReceiver(of point: CGPoint) throws {
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
        let menuBar = Int(CGWindowLevelForKey(.mainMenuWindow))
        let screenWidth = NSScreen.screens.first?.frame.width ?? 0
        // The list begins with the window in front.
        for window in windows {
            guard let bounds = window[kCGWindowBounds as String] as? NSDictionary,
                let frame = CGRect(dictionaryRepresentation: bounds), frame.contains(point),
                let owner = window[kCGWindowOwnerPID as String] as? pid_t
            else { continue }
            if owner == target.pid { return }
            if window[kCGWindowLayer as String] as? Int == menuBar {
                return try checkMenuBar(at: point)
            }
            guard let app = NSRunningApplication(processIdentifier: owner) else { continue }
            if app.bundleIdentifier == Self.finderID { return }
            // Parts of the system, such as the Dock, cover the whole screen with windows that let clicks through. A
            // smaller one is a dialog or a panel, and nobody but the user may answer a system dialog.
            guard frame.width < screenWidth || app.activationPolicy == .regular || app.bundleIdentifier == targetID
            else { continue }
            throw DriverError(
                "A window of \(app.localizedName ?? "another app") lies at \(Int(point.x)),\(Int(point.y)) and would "
                    + "get the input.")
        }
    }

    /// The menu bar shows the status items of every app side by side.
    private func checkMenuBar(at point: CGPoint) throws {
        let items = target.app.statusItems.allElementsBoundByIndex.map(\.frame)
        let menus = target.isInFront ? target.app.menuBars.menuBarItems.allElementsBoundByIndex.map(\.frame) : []
        guard (items + menus).contains(where: { $0.contains(point) }) else {
            throw DriverError("This part of the menu bar belongs to another app.")
        }
    }

    private static let finderID = "com.apple.finder"

    private var targetID: String? {
        target.pid.flatMap(NSRunningApplication.init(processIdentifier:))?.bundleIdentifier
    }

    func click(_ point: XCUICoordinate, button: String?, count: Int?, modifiers: [String]) throws {
        XCUIElement.perform(withKeyModifiers: try flags(modifiers)) {
            if button == "right" {
                point.rightClick()
            } else if count == 2 {
                point.doubleClick()
            } else {
                point.click()
            }
        }
    }

    /// Chooses an item of the menu bar, such as `["Window", "Zoom"]`.
    func choose(_ path: [String]) {
        guard let menu = path.first else { return }
        target.app.menuBars.menuBarItems[menu].click()
        for item in path.dropFirst() { target.app.menuItems[item].click() }
    }

    // MARK: - Keyboard

    /// The app to send keys through, or an error when another app would get them. With `background`, the tested app takes
    /// them although it isn't in front: they are its global shortcut, or its panel or menu is open. They then go through
    /// Finder, so Finder must be in front. Otherwise XCTest could bring it forward, and the panel would close.
    func receiver(background: Bool) throws -> XCUIApplication {
        if target.isInFront { return target.app }
        let front = NSWorkspace.shared.frontmostApplication
        // XCTest can take a moment longer to notice the switch.
        if let pid = target.pid, front?.processIdentifier == pid { return target.app }
        guard background, front?.bundleIdentifier == Self.finderID else {
            throw DriverError("\(front?.localizedName ?? "Another app") is in front and would get the keys.")
        }
        return finder
    }

    func press(_ name: String, in receiver: XCUIApplication, modifiers: [String]) throws {
        let modifiers = try flags(modifiers)
        if let key = Self.keys[name] {
            receiver.typeKey(key, modifierFlags: modifiers)
        } else if name.count == 1 {
            receiver.typeKey(name, modifierFlags: modifiers)
        } else {
            throw DriverError(
                "Unknown key \(name). Use one character or: \(Self.keys.keys.sorted().joined(separator: " ")).")
        }
    }

    func type(_ text: String, in receiver: XCUIApplication) {
        if receiver == target.app {
            receiver.typeText(text)
        } else {
            // typeText through Finder times out, single keys reach the key window. The core sends one at a time.
            for character in text { receiver.typeKey(String(character), modifierFlags: []) }
        }
    }

    private func flags(_ names: [String]) throws -> XCUIElement.KeyModifierFlags {
        try names.reduce(into: []) { flags, name in
            switch name {
            case "cmd": flags.insert(.command)
            case "ctrl": flags.insert(.control)
            case "alt": flags.insert(.option)
            case "shift": flags.insert(.shift)
            default: throw DriverError("Unknown modifier \(name).")
            }
        }
    }

    private static let keys: [String: XCUIKeyboardKey] = [
        "return": .return, "escape": .escape, "tab": .tab, "space": .space, "backspace": .delete,
        "delete": .forwardDelete, "up": .upArrow, "down": .downArrow, "left": .leftArrow, "right": .rightArrow,
        "home": .home, "end": .end, "pageup": .pageUp, "pagedown": .pageDown,
    ]
}

/// The app's test hook for the size of its window: a distributed notification with a width and a height.
struct ResizeHook: Decodable {
    let notification: String
}

@MainActor
struct WindowSize {
    private var undo: (hook: ResizeHook, size: CGSize)?

    mutating func change(to size: CGSize, hook: ResizeHook, standard: CGSize) {
        undo = (hook, standard)
        post(size, hook)
    }

    /// macOS saves the window frame for the app, so the next launch would start with the last size.
    func restore(_ app: XCUIApplication) {
        guard let undo else { return }
        app.activate()
        post(undo.size, undo.hook)
    }

    private func post(_ size: CGSize, _ hook: ResizeHook) {
        DistributedNotificationCenter.default().postNotificationName(
            Notification.Name(hook.notification), object: nil,
            userInfo: ["width": Double(size.width), "height": Double(size.height)],
            deliverImmediately: true)
        RunLoop.current.run(until: Date().addingTimeInterval(0.5))
    }
}
