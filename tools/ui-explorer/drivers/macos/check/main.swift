import AppKit

// The app that `run` drives: a window with two buttons, and a second window in front of one of them.

@MainActor
final class Marker: NSObject {
    @objc func mark(_ button: NSButton) { button.title = "clicked" }
}

@MainActor
func button(_ id: String, x: CGFloat, action: Marker) -> NSButton {
    let button = NSButton(title: id, target: action, action: #selector(Marker.mark))
    button.setAccessibilityIdentifier(id)
    button.frame = NSRect(x: x, y: 100, width: 100, height: 30)
    return button
}

@MainActor
func show(_ title: String, x: CGFloat, width: CGFloat, views: [NSView]) {
    let window = NSWindow(
        contentRect: NSRect(x: x, y: 300, width: width, height: 200), styleMask: [.titled], backing: .buffered,
        defer: false)
    window.title = title
    views.forEach { window.contentView?.addSubview($0) }
    window.makeKeyAndOrderFront(nil)
}

let app = NSApplication.shared
app.setActivationPolicy(.regular)
let marker = Marker()
let field = NSTextField(frame: NSRect(x: 20, y: 40, width: 160, height: 24))
field.setAccessibilityIdentifier("field")
show(
    "Back", x: 200, width: 400,
    views: [button("free", x: 20, action: marker), button("covered", x: 260, action: marker)])
show("Front", x: 400, width: 300, views: [field])
app.run()
