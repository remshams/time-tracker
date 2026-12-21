import AppKit
import SwiftUI

struct NewTask: View {
    @Environment(Store.self) private var store
    @State private var name = ""
    @State private var project: String?
    @State private var asksName = false
    @State private var newName = ""
    @FocusState private var focused: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.large) {
            Text("New task").font(TextRole.sheetTitle)
            Form {
                TextField("Name", text: $name).focused($focused).accessibilityIdentifier("task-name")
                // The choices of the other menus, except that a new project is entered right here.
                LabeledContent("Usual project") {
                    Menu(asksName ? "New project…" : project ?? noProject) {
                        ForEach(store.projects + [noProject], id: \.self) { name in
                            Button(name) {
                                asksName = false
                                project = name == noProject ? nil : name
                            }
                        }
                        Divider()
                        Button("New project…") { asksName = true }
                    }
                    .fixedSize()
                    .accessibilityIdentifier("task-project")
                }
                if asksName { TextField("Project name", text: $newName) }
            }
            Text("New times start with this project. You can change it for each time.")
                .font(TextRole.caption).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { store.sheet = nil }.keyboardShortcut(.cancelAction)
                Button("Create") {
                    store.addTask(name, project: asksName ? store.addProject(newName) : project)
                    store.sheet = nil
                }.keyboardShortcut(.defaultAction).disabled(name.isEmpty || asksName && newName.isEmpty)
            }
        }.padding(Spacing.xLarge).frame(width: 420).task {
            try? await Task.sleep(for: .milliseconds(80))
            focused = true
        }
    }
}

struct NewProject: View {
    @Environment(Store.self) private var store
    @State private var name = ""
    @FocusState private var focused: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.large) {
            Text("New project").font(TextRole.sheetTitle)
            TextField("Name", text: $name).focused($focused)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { store.sheet = nil }.keyboardShortcut(.cancelAction)
                Button("Create") {
                    store.sheet = nil
                    store.newProject?(store.addProject(name))
                }.keyboardShortcut(.defaultAction).disabled(name.isEmpty)
            }
        }.padding(Spacing.xLarge).frame(width: 360).task {
            try? await Task.sleep(for: .milliseconds(80))
            focused = true
        }
    }
}

struct Projects: View {
    @Environment(Store.self) private var store
    @State private var editing: String?
    @State private var name = ""
    @FocusState private var focused: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.medium) {
            Text("Projects").font(TextRole.sheetTitle)
            VStack(spacing: 0) {
                ForEach(store.projects, id: \.self) { project in
                    row(project)
                    Divider()
                }
            }
            if !store.archived.isEmpty {
                Text("Archived").font(TextRole.heading).foregroundStyle(.secondary)
                ForEach(store.archived, id: \.self) { project in
                    HStack {
                        Text(project).foregroundStyle(.secondary)
                        Spacer()
                        Button("Unarchive") {
                            store.archived.removeAll { $0 == project }
                            store.projects.append(project)
                        }.controlSize(.small)
                    }
                }
            }
            HStack {
                Text("An archived project keeps its time but can't be chosen.").font(TextRole.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Done") { store.sheet = nil }.keyboardShortcut(.defaultAction)
            }
        }.padding(Spacing.xLarge).frame(width: 480)
    }
    private func row(_ project: String) -> some View {
        let tasks = store.tasks.filter { $0.project == project }.count
        let seconds = store.logs.filter { $0.project == project }.map(store.seconds).reduce(0, +)
        return HStack(spacing: Spacing.medium) {
            if editing == project {
                TextField("Name", text: $name).focused($focused).onSubmit {
                    store.rename(project, to: name)
                    editing = nil
                }
            } else {
                Text(project).fontWeight(.medium)
                Spacer()
                Text(tasks == 1 ? "1 task" : "\(tasks) tasks").foregroundStyle(.secondary)
                Text(hm(seconds)).monospacedDigit().frame(width: 50, alignment: .trailing)
                Button("Rename") {
                    (editing, name) = (project, project)
                    DispatchQueue.main.async { focused = true }
                }.accessibilityIdentifier("rename.\(project)")
                Button("Archive") {
                    store.projects.removeAll { $0 == project }
                    store.archived.append(project)
                }.accessibilityIdentifier("archive.\(project)")
            }
        }.controlSize(.small).frame(height: 36)
    }
}

/// The menu bar menu, laid out like the app's. Each task's submenu also starts it for another project.
final class StatusMenu: NSObject, NSMenuDelegate {
    private let store: Store
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private var actions: [() -> Void] = []

    init(store: Store) {
        self.store = store
        super.init()
        item.button?.image = NSImage(systemSymbolName: "timer", accessibilityDescription: "Tagging prototype")
        item.button?.setAccessibilityIdentifier("status-item")
        let menu = NSMenu()
        menu.delegate = self
        menu.appearance = NSAppearance(named: .aqua)
        item.menu = menu
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        actions = []
        if let active = store.active {
            text("\(store.task(active.taskID).name), \(active.project ?? noProject)   \(hms(store.seconds(active)))", menu)
        } else {
            text("Not tracking", menu)
        }
        menu.addItem(.separator())
        text("Today   \(hm(store.total))", menu)
        for share in store.shares { text("\(share.id)   \(hm(share.seconds))", menu).indentationLevel = 1 }
        menu.addItem(.separator())
        for task in store.recent.prefix(6) {
            let running = store.active?.taskID == task.id
            let row = add(running ? "\(task.name), running" : task.name, menu) {}
            let sub = NSMenu()
            sub.appearance = menu.appearance
            if running, let active = store.active {
                add("Stop tracking", sub) { self.store.stop() }
                sub.addItem(.separator())
                text("Change project", sub)
                for project in store.projects {
                    add(project, sub) { self.store.setProject(log: active.id, project) }.state = active.project == project ? .on : .off
                }
            } else {
                add("Start for \(task.project ?? noProject)", sub) { self.store.startUsual(task.id, project: task.project) }
                sub.addItem(.separator())
                text("Start for another project", sub)
                for project in store.projects where project != task.project {
                    add(project, sub) { self.store.startUsual(task.id, project: project) }
                }
            }
            row.submenu = sub
        }
    }
    @discardableResult private func text(_ title: String, _ menu: NSMenu) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.isEnabled = false
        menu.addItem(item)
        return item
    }
    @discardableResult private func add(_ title: String, _ menu: NSMenu, _ action: @escaping () -> Void) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: #selector(run), keyEquivalent: "")
        item.target = self
        item.tag = actions.count
        actions.append(action)
        menu.addItem(item)
        return item
    }
    @objc private func run(_ item: NSMenuItem) { actions[item.tag]() }
}
