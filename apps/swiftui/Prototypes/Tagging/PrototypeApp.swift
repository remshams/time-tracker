import AppKit
import SwiftUI

struct Root: View {
    @Bindable var store: Store
    var demo = false
    var body: some View {
        VStack(spacing: 0) {
            if !demo { HStack {
                Picker("Option", selection: $store.option) { ForEach(Option.allCases) { Text($0.rawValue).tag($0) } }
                    .pickerStyle(.segmented).labelsHidden()
                Button("Quick Track ⌘K") { store.quickOpen ? store.closeQuick() : (store.quickOpen = true) }
                    .keyboardShortcut("k")
            }.padding(Spacing.small)
            Divider() }
            MainWindow()
                .overlay(alignment: .top) {
                    if store.quickOpen {
                        ZStack(alignment: .top) {
                            Color.black.opacity(0.12).onTapGesture { store.closeQuick() }
                            QuickTrack(store: store).padding(.top, 90)
                        }
                    }
                }
        }
        .background {
            if demo {
                Button("") { store.quickOpen ? store.closeQuick() : (store.quickOpen = true) }.keyboardShortcut("k").hidden()
            }
        }
        .overlay {
            // Not a real sheet: after one closes, hovering stops working in this bare window.
            if let sheet = store.sheet {
                ZStack {
                    Color.black.opacity(0.2).contentShape(.rect)
                    Group {
                        switch sheet {
                        case .task: NewTask()
                        case .project: NewProject()
                        case .projects: Projects()
                        }
                    }
                    .background(Color(nsColor: .windowBackgroundColor), in: .rect(cornerRadius: CornerRadius.large))
                    .shadow(color: .black.opacity(0.3), radius: 24, y: 12)
                }
            }
        }
        .environment(store)
        .frame(width: 1100, height: 760)
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                store.tick()
            }
        }
    }
}

final class QuitOnClose: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

@main enum Main {
    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        let menu = NSMenu(), item = NSMenuItem(), sub = NSMenu()
        sub.addItem(withTitle: "Quit", action: #selector(NSApplication.terminate), keyEquivalent: "q")
        item.submenu = sub
        menu.addItem(item)
        app.mainMenu = menu
        let store = Store(option: .usual)
        let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 1100, height: 760), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = "Tagging prototype"
        window.isReleasedWhenClosed = false
        let demo = CommandLine.arguments.contains("--demo")
        window.contentView = NSHostingView(rootView: Root(store: store, demo: demo))
        window.center()
        let statusMenu = StatusMenu(store: store)
        let closing = QuitOnClose()
        app.delegate = closing
        if demo {
            window.title = "Time Tracker"
            window.appearance = NSAppearance(named: .aqua)
            window.setFrameTopLeftPoint(NSPoint(x: 740, y: NSScreen.screens[0].frame.maxY - 50))
            store.startDemoDay()
            DistributedNotificationCenter.default().addObserver(forName: .init("tagging-prototype.do"), object: nil, queue: .main) { note in
                let command = note.object as? String ?? ""
                MainActor.assumeIsolated { Demo.run(command, store: store, window: window) }
            }
        }
        if demo {
            // Recording doesn't take focus from whatever else runs on this Mac.
            window.orderFrontRegardless()
        } else {
            window.makeKeyAndOrderFront(nil)
            app.activate(ignoringOtherApps: true)
        }
        let arguments = CommandLine.arguments
        if let index = arguments.firstIndex(of: "--snapshots") {
            let directory = URL(fileURLWithPath: arguments[index + 1])
            Task { await Snapshots(store: store, window: window, directory: directory).run(); app.terminate(nil) }
        }
        withExtendedLifetime((statusMenu, closing)) { app.run() }
    }
}

/// Commands from video/Driver.swift. They act inside the app, so recording needs no real mouse or keyboard.
enum Demo {
    static func run(_ command: String, store: Store, window: NSWindow) {
        let parts = command.split(separator: " ", maxSplits: 1).map(String.init)
        let argument = parts.count > 1 ? parts[1] : ""
        switch parts.first ?? "" {
        case "focus":
            NSApp.activate()
            window.makeKeyAndOrderFront(nil)
        case "skip": store.skip(minutes: Int(argument) ?? 0)
        case "quick": store.quickOpen = true
        case "hover": store.demoHover = argument.isEmpty ? nil : store.tasks.first { $0.name == argument }?.id
        case "select": store.selected = store.tasks.first { $0.name == argument }?.id
        case "day": store.selected = nil
        case "selectall": (window.firstResponder as? NSTextView)?.selectAll(nil)
        case "type":
            if let editor = window.firstResponder as? NSTextView {
                editor.insertText(argument, replacementRange: editor.selectedRange())
            }
        case "key":
            let code = UInt16(argument) ?? 0
            let characters = [36: "\r", 125: "\u{F701}", 126: "\u{F700}", 53: "\u{1B}"][Int(code)] ?? ""
            for type in [NSEvent.EventType.keyDown, .keyUp] {
                if let event = NSEvent.keyEvent(
                    with: type, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, characters: characters,
                    charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)
                {
                    window.sendEvent(event)
                }
            }
        default: print("unknown command", command)
        }
    }
}
