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
        /// Seconds since 1970 after which the driver quits the app by itself. Nil when the session has no limit.
        let deadline: Double?
        /// The process that holds the screen. The app must not stay on the screen without it.
        let supervisor: Int32
    }

    private struct Command: Decodable {
        let action: String
        // `launch`
        var arguments: [String]?
        var environment: [String: String]?
        // `launch` and `key`
        var alone: Bool?
        // `launch` and `video`
        var video: String?
        // `front`
        var other: Bool?
        // `menu`
        var items: [String]?
        // `screenshot`
        var path: String?
        // Input
        var x: Double?
        var y: Double?
        var to: CGPoint?
        var button: String?
        var count: Int?
        var modifiers: [String]?
        var dx: Double?
        var dy: Double?
        var key: String?
        var text: String?
        var background: Bool?
        // `resize`
        var size: CGSize?
        var hook: ResizeHook?
        var `default`: CGSize?
    }

    private var target: Target!
    private var input: Input!
    private var windowSize = WindowSize()
    /// What XCTest reported during the current command. A failed command must not end the session.
    nonisolated(unsafe) private var issues: [String] = []
    nonisolated(unsafe) private var isRecording = false

    nonisolated override func record(_ issue: XCTIssue) {
        let text = issue.compactDescription
        if Self.isAboutXcodeItself(text) || isRecording && Self.isAboutRecordingBadge(text) {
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

    /// macOS shows a badge in the title bar of a recorded window. In a narrow window, macOS complains about its size,
    /// and XCTest reports that like a problem of the app.
    nonisolated private static func isAboutRecordingBadge(_ issue: String) -> Bool {
        issue.hasPrefix("Invalid view geometry: ")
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
        Input.shortenConfirmation()
        let clipboard = Clipboard()
        defer { clipboard.restore() }
        serveCommands(folder: folder, session: session, clipboard: clipboard)
        // Also after a crash of the supervisor. Another copy of the app belongs to somebody else, so this leaves it
        // alone. XCTest still quits it if it controls it by mistake.
        if target.isRunning {
            windowSize.restore(target.app)
            target.app.terminate()
        }
    }

    private func serveCommands(folder: URL, session: Session, clipboard: Clipboard) {
        var number = 1
        let end = folder.appending(path: "end").path
        while Date().timeIntervalSince1970 < session.deadline ?? .infinity, kill(session.supervisor, 0) == 0,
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
            if command.alone == true, let copy = target.otherCopy() {
                throw UnsafeTarget(
                    reason: "another copy of the app runs and would react to the same global shortcuts: \(copy). Quit it "
                        + "first. If you are an agent, ask the user before you quit a copy that you didn't start")
            }
            var environment = command.environment ?? [:]
            isRecording = command.video != nil
            if let path = command.video {
                environment.merge(Video(path: path).environment()) { $1 }
            }
            return ["pid": Int(try target.launch(command.arguments ?? [], environment))]
        case "clipboard":
            if let text = clipboard.copiedText() { return ["text": text] }
            // A crash must not look like an app that copied nothing.
            try target.check()
            return [:]
        default:
            try target.check()
        }
        switch command.action {
        case "status":
            // The core shows it after the start.
            if let dialog = input.systemDialog() { return ["front": target.isInFront, "dialog": dialog] }
        case "terminate":
            target.app.terminate()
            return [:]
        case "tree":
            return try Tree(target.app).node(of: target.pid)
        case "screenshot":
            guard let path = command.path else { throw DriverError("The command needs a file.") }
            try Tree(target.app).screenshot(to: path)
            return [:]
        case "video":
            guard let path = command.video else { throw DriverError("The command needs a file.") }
            try Video(path: path).finish()
            return [:]
        case "front":
            let other = command.other == true
            (other ? input.finder : target.app).activate()
            // macOS may still be switching, and the next key would go to the wrong app.
            let deadline = Date().addingTimeInterval(10)
            while target.isInFront == other, Date() < deadline {
                RunLoop.current.run(until: Date().addingTimeInterval(0.02))
            }
            guard target.isInFront != other else { throw DriverError("macOS didn't switch to the app in 10 seconds.") }
        case "menu":
            input.choose(command.items ?? [])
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
        case "drag":
            try input.drag(command.x, command.y, to: command.to)
        case "scroll":
            try input.point(command.x, command.y).scroll(byDeltaX: command.dx ?? 0, deltaY: command.dy ?? 0)
        case "key":
            let receiver = try input.receiver(background: command.background == true)
            // Last, because somebody can open another copy at any time.
            if command.alone == true, let copy = target.otherCopy() {
                throw DriverError("Another copy of the app runs and would get this shortcut too: \(copy).")
            }
            try input.press(command.key ?? "", in: receiver, modifiers: command.modifiers ?? [])
        case "type":
            input.type(command.text ?? "", in: try input.receiver(background: command.background == true))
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
