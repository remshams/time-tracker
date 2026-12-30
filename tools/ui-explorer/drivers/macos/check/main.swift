import AppKit
import SwiftUI

// The app that `run` drives: a window with two buttons and a text to drag, and a second window in front of one of the
// buttons.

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

/// The text goes into the basket by drag and drop.
struct Basket: View {
    @State private var content = "empty"

    var body: some View {
        HStack(spacing: 60) {
            Text("apple").draggable("apple").accessibilityIdentifier("apple")
            Text(content).frame(width: 60, height: 40).background(.quaternary)
                .dropDestination(for: String.self) { items, _ in
                    content = items.joined()
                    return true
                }
                .accessibilityIdentifier("basket")
        }
    }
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

/// Shows a real system dialog, which belongs to macOS and not to this app, until somebody stops this process. It closes
/// by itself after 30 seconds.
@MainActor
func showSystemDialog() -> Never {
    let text = [
        kCFUserNotificationAlertHeaderKey: "Check of the UI explorer",
        kCFUserNotificationAlertMessageKey: "This closes by itself.",
    ]
    let dialog = CFUserNotificationCreate(nil, 30, kCFUserNotificationPlainAlertLevel, nil, text as CFDictionary)
    signal(SIGTERM, SIG_IGN)
    let stop = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
    stop.setEventHandler {
        CFUserNotificationCancel(dialog)
        exit(0)
    }
    stop.resume()
    dispatchMain()
}

if CommandLine.arguments.contains("dialog") { showSystemDialog() }
let app = NSApplication.shared
app.setActivationPolicy(.regular)
let marker = Marker()
let field = NSTextField(frame: NSRect(x: 20, y: 40, width: 160, height: 24))
field.setAccessibilityIdentifier("field")
let basket = NSHostingView(rootView: Basket())
basket.frame = NSRect(x: 10, y: 20, width: 180, height: 60)
// Its tooltip appears below the pointer, so a part of it lies outside the window.
let hint = NSTextField(labelWithString: "hint")
hint.toolTip = "This tooltip reaches out of the window."
hint.setAccessibilityIdentifier("hint")
hint.frame = NSRect(x: 230, y: 4, width: 50, height: 16)
show(
    "Back", x: 200, width: 400,
    views: [button("free", x: 20, action: marker), button("covered", x: 260, action: marker), basket])
show("Front", x: 400, width: 300, views: [field, hint])
app.run()
