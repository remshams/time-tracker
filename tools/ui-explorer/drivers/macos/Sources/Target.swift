import AppKit
import XCTest

/// Going on could send input to another copy of the app, such as the installed one with the user's data.
struct UnsafeTarget: Error {
    let reason: String
}

/// The app under test, and the proof that XCTest controls this copy of it.
@MainActor
final class Target {
    /// The app that `UITargetAppPath` names in the test configuration.
    let app = XCUIApplication()
    private let executable: String
    private let identifier: String?
    private(set) var pid: pid_t?

    init(bundle: URL) throws {
        guard let app = Bundle(url: bundle), let executable = app.executableURL else {
            throw DriverError("\(bundle.path) is no app.")
        }
        identifier = app.bundleIdentifier
        self.executable = executable.resolvingSymlinksInPath().path
    }

    var isInFront: Bool { app.state == .runningForeground }

    /// Whether the process that `launch` checked still runs.
    var isRunning: Bool {
        guard let pid else { return false }
        return Self.executable(of: pid) == executable
    }

    /// Launches the app and returns its process ID. Sends no input.
    func launch(_ arguments: [String], _ environment: [String: String]) throws -> pid_t {
        guard !isRunning else { throw DriverError("The app runs already.") }
        pid = nil
        app.launchArguments = arguments
        app.launchEnvironment = environment
        app.launch()
        // Without this wait, activate() could launch the app through LaunchServices, which picks the other copy.
        let deadline = Date().addingTimeInterval(20)
        while app.state == .notRunning, Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.02))
        }
        guard app.state != .notRunning else { throw DriverError("The app didn't start.") }
        guard let started = controlledProcess() else {
            throw UnsafeTarget(reason: "XCTest doesn't say which process it controls")
        }
        let running = Self.executable(of: started)
        guard running == executable else {
            throw UnsafeTarget(reason: "XCTest controls \(running ?? "an unknown program") instead of \(executable)")
        }
        pid = started
        return started
    }

    /// Throws unless the checked process still runs. XCTest could find another copy once it is gone.
    func check() throws {
        if let pid, let running = Self.executable(of: pid), running != executable {
            throw UnsafeTarget(reason: "process \(pid) now runs \(running) instead of \(executable)")
        }
        guard isRunning, app.state != .notRunning else {
            throw DriverError("The app isn't running. If you didn't quit it, it crashed: look at its log.")
        }
    }

    /// Another running copy of the app, wherever it lies. After `terminate`, the old process may still be in the list.
    func otherCopy() -> String? {
        guard let identifier else { return nil }
        let copy = NSRunningApplication.runningApplications(withBundleIdentifier: identifier)
            .first { $0.processIdentifier != pid && !$0.isTerminated }
        return copy.map { "process \($0.processIdentifier), \($0.bundleURL?.path ?? "unknown path")" }
    }

    /// The first line of an application's description is `Application, 0x…, pid: 123, label: 'Notes'`.
    private func controlledProcess() -> pid_t? {
        guard let match = app.debugDescription.firstMatch(of: /Application, [^\n]*?pid: (\d+)/) else { return nil }
        return pid_t(match.1)
    }

    /// The program that the kernel started for a process, whatever the process says about itself.
    private static func executable(of pid: pid_t) -> String? {
        var path = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let length = proc_pidpath(pid, &path, UInt32(path.count))
        guard length > 0 else { return nil }
        let bytes = path.prefix(Int(length)).map { UInt8(bitPattern: $0) }
        return URL(fileURLWithPath: String(decoding: bytes, as: UTF8.self)).resolvingSymlinksInPath().path
    }
}
