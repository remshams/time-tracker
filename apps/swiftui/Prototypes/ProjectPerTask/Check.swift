import AppKit

/// Plays Quick Track with key events sent to the window, compares the result and writes a PNG per step.
struct Check {
    var store: Store
    let window: NSWindow
    let directory: URL

    func run() async {
        setbuf(stdout, nil)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        window.appearance = NSAppearance(named: .aqua)
        await pause(1)
        await shot("1-task")
        store.selected = nil
        await shot("2-day")
        store.quickOpen = true
        await shot("3-quick")
        store.closeQuick()
        store.sheet = .task(project: "Globex")
        await shot("4-new-task")
        store.sheet = .projects
        await shot("5-projects")
        store.sheet = nil

        // Checkout redesign (Acme) runs at the start. "+" is the ↓ key and "^" is ↑.
        let running = "Checkout redesign / Acme"
        await play("code", "Code review / Globex", shot: "6-code")
        await play("code acme", "Code review / Acme")
        await play("code #acme", "Code review / Acme", shot: "7-code-project")
        await play("#int", "Team sync and planning / Internal", shot: "8-project-only")
        await play("release notes", "release notes / No project", shot: "9-create")
        await play("release notes #glo", "release notes / Globex", shot: "10-create-in-project")
        await play("#glo release notes", "release notes / Globex")
        await play("release notes #northwind sh", "release notes / Northwind shop")
        await play("landing page #initech", running, open: true, shot: "11-new-project")
        await play("landing page #initech+", "landing page / Initech", shot: "12-new-project-chosen")
        await play("#initech", running, open: true)
        await play("fix #123", "fix #123 / No project")
        await play("checkout", running, open: true, shot: "13-running")
        await play("checkout #glo", "checkout / Globex")
        await play("^", "nothing")

        let store = store
        store.setProject("t1", "Globex")
        report("moving a task takes all its time along", store.shares.first?.id ?? "", "Globex")
        store.move(3, to: "t3")
        report("moving a time changes its project", store.project(store.task(store.logs.first { $0.id == 3 }!.taskID)), "Internal")
        store.selected = nil
        await shot("16-legend")
        store.collapsed = ["Globex", "Internal"]
        await shot("19-collapsed")
        store.setProject("t1", "Acme")
        store.start("t1")
        store.selected = nil
        store.collapsed = Set(store.tasks.map(store.project))
        await shot("20-all-collapsed")
        store.rename("Acme", to: "Acme Corp")
        report("renaming keeps a project collapsed", store.collapsed.contains("Acme Corp") ? "collapsed" : "open", "collapsed")
        store.rename("Acme Corp", to: "Acme")
        store.addTask("Release notes", project: "Acme")
        report("adding a task expands its project", store.collapsed.contains("Acme") ? "collapsed" : "open", "open")
        store.setProject("t1", "Globex")
        store.filter = "Internal"
        report("showing one project expands it", store.collapsed.contains("Internal") ? "collapsed" : "open", "open")
        await shot("17-filter")
        store.start("t6")
        report("starting a task the filter hides shows all projects", store.filter ?? "all", "all")
        store.addTask("Newsletter", project: "Northwind shop")
        store.start("t7")
        await shot("18-five-projects")
        store.archive("Globex")
        report("an archived project's tasks aren't offered", store.rows.contains { $0.section == "Globex" } ? "offered" : "hidden", "hidden")
        store.selected = nil
        await shot("14-archived")
        window.appearance = NSAppearance(named: .darkAqua)
        store.quickOpen = true
        await shot("15-dark")
    }

    /// Each run starts from the sample data.
    private func play(_ keys: String, _ expected: String, open: Bool = false, shot name: String? = nil) async {
        let fresh = Store()
        store.selected = "t1"
        (store.tasks, store.logs, store.projects, store.archived) = (fresh.tasks, fresh.logs, fresh.projects, fresh.archived)
        store.closeQuick()
        await pause(0.2)
        store.quickOpen = true
        await pause(0.4)
        for character in keys {
            switch character {
            case "+": await key(125, "\u{F701}")
            case "^": await key(126, "\u{F700}")
            default: await key(0, String(character))
            }
        }
        if let name { await shot(name) }
        await key(36)
        let now = store.activeTask.map { "\($0.name) / \(store.project($0))" } ?? "nothing"
        report(keys, now + (store.quickOpen ? ", open" : ""), expected + (open ? ", open" : ""))
    }
    private func report(_ step: String, _ result: String, _ expected: String) {
        print(result == expected ? "ok  " : "FAIL", step, "->", result, result == expected ? "" : "(expected \(expected))")
    }
    private func pause(_ seconds: Double) async { try? await Task.sleep(for: .seconds(seconds)) }
    private func key(_ code: UInt16, _ characters: String = "\r") async {
        for kind in [NSEvent.EventType.keyDown, .keyUp] {
            window.sendEvent(NSEvent.keyEvent(
                with: kind, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, characters: characters,
                charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)!)
        }
        await pause(0.03)
    }
    private func shot(_ name: String) async {
        await pause(0.4)
        typealias Capture = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        let handle = dlopen("/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics", RTLD_NOW)
        guard let symbol = dlsym(handle, "CGWindowListCreateImage"),
            let image = unsafeBitCast(symbol, to: Capture.self)(.null, 8, UInt32(window.windowNumber), 1 | 8)?.takeRetainedValue(),
            let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
        else { return print("no image for", name) }
        try? png.write(to: directory.appendingPathComponent("\(name).png"))
    }
}
