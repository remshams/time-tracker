import AppKit
import ScreenCaptureKit
import SwiftUI

// Plays the walkthrough on the prototype and records it, without the real mouse or keyboard: it presses
// controls through Accessibility, sends keys and text as commands the prototype runs itself, and draws the pointer, the
// click rings and the captions into the video. The video holds only the prototype's windows, so whatever else runs on
// this Mac neither shows up nor gets disturbed.

nonisolated(unsafe) var pid: pid_t = 0
/// The recorded area in screen coordinates, top left origin. The prototype's window sits at (740, 50).
let region = CGRect(x: 680, y: 0, width: 1240, height: 960)

/// What the compositor draws over the windows. Only the story thread writes it.
nonisolated final class Overlay: @unchecked Sendable {
    var pointer = CGPoint(x: 1300, y: 600)
    var pressed = false
    var caption: CGImage?
    /// Where the menu bar item sits. The system draws its icon, so the capture of the prototype lacks it.
    var icon = CGPoint.zero
    let lock = NSLock()
    func set(_ change: (Overlay) -> Void) { lock.lock(); change(self); lock.unlock() }
    func read() -> (CGPoint, Bool, CGImage?) { lock.lock(); defer { lock.unlock() }; return (pointer, pressed, caption) }
}
nonisolated(unsafe) let overlay = Overlay()

nonisolated func wait(_ seconds: Double) { usleep(UInt32(seconds * 1_000_000)) }

// MARK: Captions

struct CaptionView: View {
    let title: String
    let text: String
    let keys: String
    var body: some View {
        HStack(alignment: .center, spacing: 20) {
            VStack(alignment: .leading, spacing: 5) {
                Text(title).font(.system(size: 24, weight: .semibold))
                if !text.isEmpty { Text(text).font(.system(size: 17)).opacity(0.82) }
            }
            Spacer()
            if !keys.isEmpty {
                Text(keys).font(.system(size: 20, weight: .medium))
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .background(.white.opacity(0.16), in: .rect(cornerRadius: 8))
            }
        }
        .foregroundStyle(.white).padding(.horizontal, 60)
        .frame(width: 1240, height: 110).background(Color(red: 0.13, green: 0.17, blue: 0.24))
    }
}

nonisolated(unsafe) var shown = (title: "", text: "", keys: "")
nonisolated func render() {
    let image = DispatchQueue.main.sync {
        let renderer = ImageRenderer(content: CaptionView(title: shown.title, text: shown.text, keys: shown.keys))
        renderer.scale = 1
        return renderer.cgImage
    }
    overlay.set { $0.caption = image }
}
nonisolated func say(_ title: String, _ text: String, hold: Double = 2.2) {
    shown = (title, text, "")
    render()
    wait(hold)
}
nonisolated func show(_ keys: String) {
    shown.keys = keys
    render()
}

// MARK: Accessibility

nonisolated func value(_ element: AXUIElement, _ name: String) -> AnyObject? {
    var result: AnyObject?
    AXUIElementCopyAttributeValue(element, name as CFString, &result)
    return result
}
nonisolated func find(_ element: AXUIElement, depth: Int = 0, _ match: (AXUIElement) -> Bool) -> AXUIElement? {
    if match(element) { return element }
    guard depth < 40 else { return nil }
    var children = value(element, kAXChildrenAttribute) as? [AXUIElement] ?? []
    if depth == 0, let extras = value(element, "AXExtrasMenuBar") { children.append(extras as! AXUIElement) }
    for child in children { if let found = find(child, depth: depth + 1, match) { return found } }
    return nil
}
nonisolated func frame(_ element: AXUIElement) -> CGRect {
    var origin = CGPoint.zero, size = CGSize.zero
    if let position = value(element, kAXPositionAttribute) { AXValueGetValue(position as! AXValue, .cgPoint, &origin) }
    if let extent = value(element, kAXSizeAttribute) { AXValueGetValue(extent as! AXValue, .cgSize, &size) }
    return CGRect(origin: origin, size: size)
}
nonisolated func fail(_ message: String) -> Never {
    print(message)
    exit(1)
}
nonisolated func locate(_ what: String, _ match: @escaping (AXUIElement) -> Bool) -> AXUIElement {
    for _ in 0..<40 {
        if let found = find(AXUIElementCreateApplication(pid), { match($0) && frame($0).width > 0 }) { return found }
        wait(0.1)
    }
    fail("NOT FOUND \(what)")
}
nonisolated func id(_ name: String) -> AXUIElement { locate(name) { value($0, kAXIdentifierAttribute) as? String == name } }
nonisolated func button(_ title: String) -> AXUIElement {
    locate(title) {
        value($0, kAXRoleAttribute) as? String == kAXButtonRole
            && (value($0, kAXTitleAttribute) as? String == title || value($0, kAXDescriptionAttribute) as? String == title)
    }
}
nonisolated func menuItem(_ title: String) -> AXUIElement {
    // An item with a subtitle can carry both texts in its title.
    var seen: Set<String> = []
    for _ in 0..<40 {
        let found = find(AXUIElementCreateApplication(pid)) {
            guard value($0, kAXRoleAttribute) as? String == kAXMenuItemRole, frame($0).width > 0 else { return false }
            let item = $0
            let texts = [kAXTitleAttribute, kAXDescriptionAttribute].compactMap { value(item, $0) as? String }
            seen.formUnion(texts)
            return texts.contains { $0.hasPrefix(title) }
        }
        if let found { return found }
        wait(0.1)
    }
    fail("NOT FOUND menu item \(title), saw \(seen)")
}

// MARK: Pointer and input

nonisolated func center(_ element: AXUIElement) -> CGPoint {
    let rect = frame(element)
    return CGPoint(x: rect.midX, y: rect.midY)
}
nonisolated func glide(_ target: CGPoint, _ duration: Double = 0.7) {
    let start = overlay.read().0, steps = Int(duration * 50)
    for step in 1...steps {
        let t = Double(step) / Double(steps), eased = t * t * (3 - 2 * t)
        overlay.set { $0.pointer = CGPoint(x: start.x + (target.x - start.x) * eased, y: start.y + (target.y - start.y) * eased) }
        usleep(20000)
    }
}
/// Moves the drawn pointer onto the element, shows a click and presses it through Accessibility.
nonisolated func click(_ element: AXUIElement, hold: Double = 0.35) {
    glide(center(element))
    // Menus open only in the active app, and other apps on this Mac can take that role in the meantime.
    AXUIElementSetAttributeValue(AXUIElementCreateApplication(pid), kAXFrontmostAttribute as CFString, kCFBooleanTrue)
    if value(element, kAXRoleAttribute) as? String == kAXMenuItemRole {
        AXUIElementSetAttributeValue(element, kAXSelectedAttribute as CFString, kCFBooleanTrue)
    }
    wait(hold)
    overlay.set { $0.pressed = true }
    // A menu bar item's menu holds the press until it closes. Waiting less lets the story go on while it's open.
    if value(element, kAXRoleAttribute) as? String == kAXMenuBarItemRole { AXUIElementSetMessagingTimeout(element, 1.5) }
    var result = AXUIElementPerformAction(element, kAXPressAction as CFString)
    // Text fields can't be pressed; a click on one focuses it.
    if result != .success, value(element, kAXRoleAttribute) as? String == kAXTextFieldRole {
        result = AXUIElementSetAttributeValue(element, kAXFocusedAttribute as CFString, kCFBooleanTrue)
    }
    // Opening a menu blocks the press until the menu closes, so the call reports it can't complete.
    if result != .success, result != .cannotComplete { fail("PRESS FAILED \(result.rawValue) \(String(describing: value(element, kAXIdentifierAttribute) ?? value(element, kAXTitleAttribute)))") }
    wait(0.15)
    overlay.set { $0.pressed = false }
    wait(0.5)
}
/// A click whose effect the prototype carries out itself, for rows and labels that aren't buttons.
nonisolated func click(_ element: AXUIElement, command: String) {
    glide(center(element))
    wait(0.35)
    overlay.set { $0.pressed = true }
    send(command)
    wait(0.15)
    overlay.set { $0.pressed = false }
    wait(0.5)
}
/// Moves the pointer to an empty spot, so it doesn't cover the pill.
nonisolated func park() { glide(CGPoint(x: 1500, y: 780), 0.6) }
nonisolated func send(_ command: String) {
    DistributedNotificationCenter.default().postNotificationName(
        .init("project-prototype.do"), object: command, userInfo: nil, deliverImmediately: true)
}
nonisolated func type(_ text: String) {
    for character in text {
        send("type \(character)")
        wait(0.13)
    }
}
nonisolated func key(_ code: Int, _ name: String) {
    show(name)
    send("key \(code)")
    wait(0.7)
}
nonisolated func enter() { key(36, "Return") }
nonisolated func quick(_ text: String = "", read: Double = 1.8) {
    show("⌘ K")
    send("quick")
    wait(0.6)
    if !text.isEmpty {
        show(text)
        type(text)
        _ = locate("typed text " + text) {
            value($0, kAXRoleAttribute) as? String == kAXTextFieldRole && value($0, kAXValueAttribute) as? String == text
        }
    }
    wait(read)
}
nonisolated func later(_ minutes: Int, _ text: String) {
    send("skip \(minutes)")
    say(text, "", hold: 1.4)
}

/// Fails the take unless the top of the window, where the timer pill sits, shows all these texts.
nonisolated func expect(_ texts: String...) {
    for _ in 0..<20 {
        var seen = ""
        if let window = find(AXUIElementCreateApplication(pid), { value($0, kAXRoleAttribute) as? String == kAXWindowRole }) {
            _ = find(window) { element in
                if frame(element).midY < 130 {
                    for name in [kAXTitleAttribute, kAXValueAttribute, kAXDescriptionAttribute] {
                        if let text = value(element, name) as? String { seen += text + "|" }
                    }
                }
                return false
            }
        }
        if texts.allSatisfy(seen.contains) { return print("ok", texts) }
        wait(0.1)
    }
    fail("UNEXPECTED STATE, wanted \(texts)")
}

// MARK: Story

nonisolated func story(_ recorder: Recorder?) {
    // Menus open only in the active app, and a background launch doesn't make the prototype active.
    AXUIElementSetAttributeValue(AXUIElementCreateApplication(pid), kAXFrontmostAttribute as CFString, kCFBooleanTrue)
    wait(0.5)
    let icon = center(id("status-item"))
    overlay.set { $0.icon = icon }
    shown = ("Projects in Time Tracker", "Every task belongs to one project, and all its time counts there.", "")
    render()
    recorder?.start { exit(0) }
    say("Projects in Time Tracker", "Every task belongs to one project, and all its time counts there.", hold: 3)

    say("1. Create a task in a project", "New task asks for a name and a project.", hold: 0.8)
    click(id("new-task"))
    wait(0.4)
    click(id("task-name"))
    type("Onboarding emails")
    click(id("task-project"))
    click(menuItem("Globex"), hold: 0.6)
    wait(0.6)
    click(button("Create"))
    wait(1)

    say("2. Start it from the sidebar", "The sidebar groups tasks by project. There is no project to choose.", hold: 0.8)
    let row = id("row.Onboarding emails")
    glide(CGPoint(x: frame(row).midX + 60, y: frame(row).midY + 8))
    send("hover Onboarding emails")
    wait(0.6)
    click(id("play"))
    send("hover ")
    park()
    expect("Onboarding emails", "Globex")
    wait(1.2)
    later(45, "45 minutes later")

    say("3. Quick Track shows tasks by project", "The project worked on last comes first.", hold: 0.8)
    quick(read: 2.2)
    say("The same work for two projects is two tasks", "While typing, each row names its project.", hold: 0.3)
    show("code")
    type("code")
    wait(2.4)
    enter()
    expect("Code review", "Globex")
    wait(1)
    later(30, "30 minutes later")

    say("4. Pick the project with #", "The start of a project's name is enough.", hold: 1)
    quick("code #ac", read: 2.2)
    enter()
    expect("Code review", "Acme")
    wait(1)
    later(40, "40 minutes later")

    say("5. Create a task in a project", "Without a # the new task has no project.", hold: 1)
    quick("release notes #glo", read: 2.2)
    enter()
    expect("release notes", "Globex")
    wait(1)
    later(20, "20 minutes later")

    say("6. New task and new project in one line", "Return alone never creates a project, so a typo can't. Press \u{2193} first.", hold: 1.2)
    quick("landing page #initech", read: 2)
    key(125, "\u{2193}")
    wait(1)
    enter()
    expect("landing page", "Initech")
    wait(1)
    later(25, "25 minutes later")

    say("7. Stop from Quick Track", "The up arrow selects the running task, Return stops it.", hold: 0.8)
    quick(read: 0.6)
    key(126, "\u{2191}")
    wait(0.8)
    enter()
    expect("Start")
    wait(1)

    say("8. Move a task to another project", "All its time moves along, also the earlier one.", hold: 0.8)
    click(id("row.Onboarding emails"), command: "select Onboarding emails")
    wait(0.6)
    click(id("task-menu"))
    click(menuItem("Internal"), hold: 0.8)
    wait(2)

    say("9. See where the day went", "The day view adds up time by project.", hold: 0.8)
    click(id("today"), command: "day")
    park()
    wait(2.8)

    say("10. Show one project", "Click a name under the bar. Click it again to see all.", hold: 0.8)
    click(id("legend.Internal"))
    wait(2)
    click(id("legend.Internal"))
    wait(0.8)

    say("11. Collapse projects", "A closed project still shows its total and the number of tasks.", hold: 0.8)
    click(button("Collapse Acme"))
    click(button("Collapse Globex"))
    wait(1.8)
    click(button("Expand Acme"))
    click(button("Expand Globex"))
    wait(0.8)

    say("12. Rename or archive projects", "An archived project keeps its tasks and time.", hold: 0.8)
    click(id("projects"))
    wait(0.6)
    click(id("rename.Initech"))
    wait(0.3)
    send("selectall")
    type("Initech website")
    enter()
    show("")
    wait(0.8)
    click(id("archive.Northwind shop"))
    wait(1.4)
    click(button("Done"))
    wait(1)

    say("13. Start from the menu bar", "One click is enough, because the task knows its project.", hold: 0.8)
    click(id("status-item"))
    wait(1.4)
    click(menuItem("Onboarding emails"), hold: 1)
    expect("Onboarding emails", "Internal")
    park()
    wait(1.6)
    click(id("pill"), hold: 0.6)
    expect("Start")
    park()

    say("One project per task", "Prototype with sample data. Nothing here is in the real app yet.", hold: 3)
}

// MARK: Recording

nonisolated final class Box<T>: @unchecked Sendable { var value: T? }

/// Composes the prototype's windows, the pointer and the caption, and writes the frames to ffmpeg.
nonisolated final class Recorder: @unchecked Sendable {
    let process = Process()
    let input = Pipe()
    var running = true
    let lock = NSLock()

    init(output: String) {
        process.executableURL = URL(fileURLWithPath: "/opt/homebrew/bin/ffmpeg")
        process.arguments = [
            "-nostdin", "-v", "error", "-y", "-f", "rawvideo", "-pixel_format", "bgra", "-video_size", "1240x960",
            "-framerate", "25", "-i", "-", "-c:v", "libx264", "-preset", "fast", "-crf", "18", "-pix_fmt", "yuv420p",
            "-movflags", "+faststart", output,
        ]
        process.standardInput = input
        try! process.run()
    }

    func stop() {
        lock.lock()
        running = false
        lock.unlock()
    }

    static func filter() -> SCContentFilter {
        let box = Box<SCContentFilter>()
        let done = DispatchSemaphore(value: 0)
        SCShareableContent.getExcludingDesktopWindows(false, onScreenWindowsOnly: true) { content, error in
            guard let content else { fail("NO CAPTURE \(String(describing: error))") }
            let apps = content.applications.filter { $0.processID == pid }
            box.value = SCContentFilter(display: content.displays[0], including: apps, exceptingWindows: [])
            done.signal()
        }
        done.wait()
        return box.value!
    }

    static func capture(_ filter: SCContentFilter, _ config: SCStreamConfiguration) -> CGImage? {
        let box = Box<CGImage>()
        let done = DispatchSemaphore(value: 0)
        SCScreenshotManager.captureImage(contentFilter: filter, configuration: config) { image, _ in
            box.value = image
            done.signal()
        }
        done.wait()
        return box.value
    }

    func start(done: @escaping @Sendable () -> Void) {
        Thread.detachNewThread { [self] in
            // Only the prototype's windows, including its menus and its menu bar item, on a clear background.
            let filter = Self.filter()
            let config = SCStreamConfiguration()
            config.sourceRect = region
            config.width = Int(region.width)
            config.height = Int(region.height)
            config.showsCursor = false
            config.backgroundColor = .clear
            let width = 1240, height = 960
            let timer = NSImage(systemSymbolName: "timer", accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 32, weight: .regular))?.cgImage(forProposedRect: nil, context: nil, hints: nil)
            let icon = overlay.icon
            let cursor = NSCursor.arrow.image.cgImage(forProposedRect: nil, context: nil, hints: nil)
            var buffer = [UInt8](repeating: 0, count: width * height * 4)
            let begin = Date()
            var written = 0
            while true {
                lock.lock()
                let go = running
                lock.unlock()
                if !go { break }
                let image = Self.capture(filter, config)
                let (pointer, pressed, caption) = overlay.read()
                buffer.withUnsafeMutableBytes { bytes in
                    let context = CGContext(
                        data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
                    // Core Graphics counts from the bottom; the screen and the region from the top.
                    let flip = { (y: CGFloat, h: CGFloat) in CGFloat(height) - (y - region.minY) - h }
                    context.setFillColor(CGColor(red: 0.62, green: 0.69, blue: 0.78, alpha: 1))
                    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
                    context.setFillColor(CGColor(red: 0.86, green: 0.88, blue: 0.91, alpha: 1))
                    context.fill(CGRect(x: 0, y: flip(0, 24), width: CGFloat(width), height: 24))
                    if let timer {
                        context.draw(timer, in: CGRect(x: icon.x - region.minX - 8, y: flip(4, 16), width: 16, height: 16))
                    }
                    if let image { context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height)) }
                    if let caption { context.draw(caption, in: CGRect(x: 0, y: 0, width: 1240, height: 110)) }
                    let x = pointer.x - region.minX
                    let y = flip(pointer.y, 0)
                    if pressed {
                        context.setStrokeColor(CGColor(red: 0.04, green: 0.52, blue: 1, alpha: 0.9))
                        context.setLineWidth(3)
                        context.strokeEllipse(in: CGRect(x: x - 20, y: y - 20, width: 40, height: 40))
                    }
                    if let cursor {
                        let size = CGSize(width: 26, height: 26 * CGFloat(cursor.height) / CGFloat(cursor.width))
                        context.setShadow(offset: CGSize(width: 0, height: -1), blur: 3)
                        context.draw(cursor, in: CGRect(x: x - 5, y: y - size.height + 5, width: size.width, height: size.height))
                        context.setShadow(offset: .zero, blur: 0)
                    }
                }
                // Repeats the frame when a capture was slow, so the video keeps real time.
                let due = Int(Date().timeIntervalSince(begin) * 25) + 1
                while written < due {
                    input.fileHandleForWriting.write(Data(buffer))
                    written += 1
                }
                let rest = begin.addingTimeInterval(Double(written) / 25).timeIntervalSinceNow
                if rest > 0 { wait(rest) }
            }
            try? input.fileHandleForWriting.close()
            process.waitUntilExit()
            done()
        }
    }
}

@main enum Main {
    static func main() {
        pid = pid_t(CommandLine.arguments[1])!
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let recorder = CommandLine.arguments.count > 2 ? Recorder(output: CommandLine.arguments[2]) : nil
        Thread.detachNewThread {
            story(recorder)
            print("done")
            wait(0.5)
            if let recorder { recorder.stop() } else { exit(0) }
        }
        app.run()
    }
}
