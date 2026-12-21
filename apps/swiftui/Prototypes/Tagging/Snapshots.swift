import AppKit

/// Plays each option with real key events, writes a PNG per step and prints the resulting state.
struct Snapshots {
    let store: Store
    let window: NSWindow
    let directory: URL

    func run() async {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        window.appearance = NSAppearance(named: .aqua)
        await pause(1)
        for option in Option.allCases {
            let name = String(option.rawValue.prefix(1)).lowercased()
            store.option = option
            store.selected = "t2"
            await shot("\(name)-1-task")
            store.selected = nil
            await shot("\(name)-2-day")
            store.quickOpen = true
            await shot("\(name)-3-quick")
            await type("code")
            await shot("\(name)-4-code")
            // "Code review for Globex", the case that separates the options.
            switch option {
            case .project: await type(" glo")
            case .hashtags: await type(" #glo")
            case .ask:
                await key(36)
                await shot("\(name)-4-step")
                await type("glo")
            case .current: await key(48, "\t")
            case .usual: await type(" #glo")
            }
            await shot("\(name)-5-globex")
            await key(36)
            report(name, "start code review for Globex")
            if option == .usual { await usual() }
        }
    }

    private func usual() async {
        await open("#int")
        await shot("e-6-retag")
        await key(36)
        report("e", "change the running time to Internal")
        await open("landing page #initech")
        await shot("e-8-new")
        await key(36)
        report("e", "Return alone must not create the project")
        await key(125, "\u{F701}")
        await key(36)
        report("e", "create task and project")
        for (text, expected) in [
            ("code #int", "Code review / Internal"), ("#glo code", "Code review / Globex"),
            ("code #northwind sh", "Code review / Northwind shop"), ("code #no pro", "Code review / -"),
            ("hiring #acme", "Hiring interviews / Acme / usual Acme"), ("fix #123", "fix #123 / -"),
        ] {
            store.reset()
            await open(text)
            if text == "code #int" { await shot("e-7-override") }
            await key(36)
            report("e", "\(text) expects \(expected)")
        }
        for (active, text, expected) in [
            ("Globex", "code", "Code review / Acme"), ("Acme", "code #acme", "still Code review / Acme, open"),
            ("Acme", "#acme", "still Code review / Acme, open"), ("Acme", "code #ace", "still Code review / Acme, open"),
        ] {
            store.reset()
            store.start("t2", project: active)
            await open(text)
            await key(36)
            report("e", "running for \(active), \(text) expects \(expected)")
        }
        store.reset()
        store.start("t2", project: "Acme")
        await open("code")
        await shot("e-13-recent-projects")
        store.closeQuick()
        await open("#")
        await shot("e-14-all-projects")
        store.reset()
        store.projects.append("North")
        await open("code #north")
        await key(36)
        report("e", "code #north expects the exact name North")
        store.reset()
        store.start("t7", project: nil)
        store.setProject(log: store.active!.id, "Internal")
        report("e", "correcting a task without a project expects usual Internal")
        // Correcting the running task by name: the header offers it, one row up.
        store.reset()
        store.start("t2", project: "Acme")
        await open("code #int")
        await shot("e-12-running")
        store.filter = "Globex"
        store.closeQuick()
        await shot("e-9-filter")
        window.appearance = NSAppearance(named: .darkAqua)
        store.reset()
        await open("code #glo")
        await shot("e-10-dark")
        store.closeQuick()
        await shot("e-11-dark-main")
    }

    private func open(_ text: String) async {
        store.quickOpen = true
        await pause(0.4)
        await type(text)
    }
    private func report(_ name: String, _ step: String) {
        let active = store.active
        print(name, step, "->", active.map { "\(store.task($0.taskID).name) / \($0.project ?? "-") / usual \(store.task($0.taskID).project ?? "-")" } ?? "nothing", "open:", store.quickOpen)
    }
    private func pause(_ seconds: Double) async { try? await Task.sleep(for: .seconds(seconds)) }
    private func type(_ text: String) async { for character in text { await key(0, String(character)) } }
    private func key(_ code: UInt16, _ characters: String = "\r") async {
        for kind in [NSEvent.EventType.keyDown, .keyUp] {
            let event = NSEvent.keyEvent(
                with: kind, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, characters: characters,
                charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)!
            NSApp.sendEvent(event)
        }
        await pause(0.05)
    }
    private func shot(_ name: String) async {
        await pause(0.5)
        typealias Capture = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        let handle = dlopen("/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics", RTLD_NOW)
        guard let symbol = dlsym(handle, "CGWindowListCreateImage"),
            let image = unsafeBitCast(symbol, to: Capture.self)(.null, 8, UInt32(window.windowNumber), 1 | 8)?.takeRetainedValue(),
            let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
        else { return print("no image for", name) }
        try? png.write(to: directory.appendingPathComponent("\(name).png"))
    }
}
