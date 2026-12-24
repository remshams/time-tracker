import AppKit
import XCTest

/// Launches the app and runs one command at a time until the session ends. PROTOCOL.md describes the messages.
///
/// This is a UI test only because Xcode's test runner may click, type and take screenshots. It asserts nothing.
@MainActor
final class Driver: XCTestCase {
    private struct Session: Decodable {
        /// The app bundle under test.
        let app: String
        /// Seconds since 1970 after which the driver quits the app by itself.
        let deadline: Double
        /// The process that holds the screen. The app must not stay on the screen without it.
        let supervisor: Int32
    }

    private struct Command: Decodable {
        let action: String
        // `launch`
        var arguments: [String]?
        var environment: [String: String]?
        // `front`
        var other: Bool?
        // `menu`
        var path: MenuOrFile?
        // Input
        var x: Double?
        var y: Double?
        var button: String?
        var count: Int?
        var modifiers: [String]?
        var dx: Double?
        var dy: Double?
        var key: String?
        var text: String?
        var background: Bool?
        // `resize`
        var size: [Double]?
        var hook: ResizeHook?
        var `default`: [Double]?
    }

    /// `menu` names a path of menus, `screenshot` the path of a file.
    private enum MenuOrFile: Decodable {
        case menu([String])
        case file(String)

        init(from decoder: any Decoder) throws {
            let container = try decoder.singleValueContainer()
            if let file = try? container.decode(String.self) {
                self = .file(file)
            } else {
                self = .menu(try container.decode([String].self))
            }
        }
    }

    private var target: Target!
    private var input: Input!
    private var windowSize = WindowSize()
    /// What XCTest reported during the current command. A failed command must not end the session.
    nonisolated(unsafe) private var issues: [String] = []

    nonisolated override func record(_ issue: XCTIssue) {
        let text = issue.compactDescription
        if Self.isAboutXcodeItself(text) {
            print("Ignored: \(text)")
        } else {
            issues.append(text)
        }
    }

    /// Xcode reports a wait inside its own frameworks about once per launch, whatever command runs at that time.
    nonisolated private static func isAboutXcodeItself(_ issue: String) -> Bool {
        issue.hasPrefix(
            "[Internal] Thread running at User-interactive quality-of-service class waiting on a lower QoS thread")
    }

    func testDriveSession() throws {
        guard let path = ProcessInfo.processInfo.environment["UI_EXPLORER_FOLDER"] else {
            throw XCTSkip("The run script starts this driver.")
        }
        continueAfterFailure = true
        let folder = URL(fileURLWithPath: path, isDirectory: true)
        let session = try JSONDecoder().decode(
            Session.self, from: Data(contentsOf: folder.appending(path: "driver.json")))
        // Connects the runner to the window server. Without it, a click before the first screenshot can abort in
        // SkyLight (CGS_REQUIRE_INIT).
        _ = NSScreen.screens
        target = try Target(bundle: URL(fileURLWithPath: session.app))
        input = Input(target: target)
        let clipboard = Clipboard()
        defer { clipboard.restore() }
        serveCommands(folder: folder, session: session, clipboard: clipboard)
        // Also after a crash of the supervisor. Another copy of the app belongs to somebody else and keeps running.
        if target.isRunning {
            windowSize.restore(target.app)
            target.app.terminate()
        }
    }

    private func serveCommands(folder: URL, session: Session, clipboard: Clipboard) {
        var number = 1
        let end = folder.appending(path: "end").path
        while Date().timeIntervalSince1970 < session.deadline, kill(session.supervisor, 0) == 0,
            !FileManager.default.fileExists(atPath: end)
        {
            guard let data = try? Data(contentsOf: folder.appending(path: "command-\(number).json")) else {
                RunLoop.current.run(until: Date().addingTimeInterval(0.01))
                continue
            }
            issues = []
            var answer: [String: Any]
            var isSafe = true
            do {
                answer = ["result": try run(JSONDecoder().decode(Command.self, from: data), clipboard: clipboard)]
                if !issues.isEmpty { answer = ["error": issues.joined(separator: "\n")] }
            } catch let problem as UnsafeTarget {
                answer = ["fatal": problem.reason]
                isSafe = false
            } catch {
                answer = ["error": (issues + [error.localizedDescription]).joined(separator: "\n")]
            }
            do {
                try JSONSerialization.data(withJSONObject: answer)
                    .write(to: folder.appending(path: "answer-\(number).json"), options: .atomic)
            } catch {
                print("Can't answer command \(number): \(error)")
                return
            }
            if !isSafe { return }
            number += 1
        }
    }

    private func run(_ command: Command, clipboard: Clipboard) throws -> [String: Any] {
        switch command.action {
        case "launch":
            return ["pid": Int(try target.launch(command.arguments ?? [], command.environment ?? [:]))]
        case "clipboard":
            return ["text": try clipboard.copiedText()]
        default:
            try target.check()
        }
        switch command.action {
        case "status": break
        case "terminate":
            target.app.terminate()
            return [:]
        case "tree":
            return try Tree(target.app).node()
        case "screenshot":
            guard case .file(let path) = command.path else { throw DriverError("The command needs a file.") }
            try Tree(target.app).screenshot(to: path)
            return [:]
        case "front":
            (command.other == true ? input.finder : target.app).activate()
        case "menu":
            guard case .menu(let path) = command.path else { throw DriverError("The command needs a menu.") }
            input.choose(path)
        case "resize":
            guard let hook = command.hook, let size = command.size, let standard = command.default else {
                throw DriverError("The command needs a size, a hook and a default size.")
            }
            windowSize.change(to: size, hook: hook, standard: standard)
        case "click":
            try input.click(
                input.point(command.x, command.y), button: command.button, count: command.count,
                modifiers: command.modifiers ?? [])
        case "hover":
            try input.point(command.x, command.y).hover()
        case "scroll":
            try input.point(command.x, command.y).scroll(byDeltaX: command.dx ?? 0, deltaY: command.dy ?? 0)
        case "key":
            try input.checkKeys(background: command.background == true)
            try input.press(command.key ?? "", modifiers: command.modifiers ?? [])
        case "type":
            try input.checkKeys(background: command.background == true)
            input.type(command.text ?? "")
        default:
            throw DriverError("Unknown action \(command.action).")
        }
        return ["front": target.isInFront]
    }
}

struct DriverError: LocalizedError {
    let errorDescription: String?

    init(_ text: String) { errorDescription = text }
}
