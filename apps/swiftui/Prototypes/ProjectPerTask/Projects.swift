import AppKit
import SwiftUI

struct NewTask: View {
    @Environment(Store.self) private var store
    @State private var name = ""
    @State var project: String?
    @State private var asksName = false
    @State private var newName = ""
    @FocusState private var focused: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.large) {
            Text("New task").font(TextRole.sheetTitle)
            Form {
                TextField("Name", text: $name).focused($focused).accessibilityIdentifier("task-name")
                // A new project is entered right here instead of in a second dialog.
                LabeledContent("Project") {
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
                    .fixedSize().accessibilityIdentifier("task-project")
                }
                if asksName { TextField("Project name", text: $newName) }
            }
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
    let choose: (String?) -> Void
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
                    choose(store.addProject(name))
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
                        Button("Unarchive") { store.unarchive(project) }.controlSize(.small)
                    }
                }
            }
            HStack {
                Text("An archived project keeps its tasks and time.").font(TextRole.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Done") { store.sheet = nil }.keyboardShortcut(.defaultAction)
            }
        }.padding(Spacing.xLarge).frame(width: 480)
    }
    private func row(_ project: String) -> some View {
        let ids = Set(store.tasks.filter { $0.project == project }.map(\.id))
        let tasks = ids.count
        let seconds = store.logs.filter { ids.contains($0.taskID) }.map(store.seconds).reduce(0, +)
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
                Button("Archive") { store.archive(project) }.accessibilityIdentifier("archive.\(project)")
            }
        }.controlSize(.small).frame(height: 36)
    }
}

/// The menu bar menu, laid out like the app's. One click starts a task, since its project is known.
final class StatusMenu: NSObject, NSMenuDelegate {
    private let store: Store
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private var actions: [() -> Void] = []

    init(store: Store) {
        self.store = store
        super.init()
        item.button?.image = NSImage(systemSymbolName: "timer", accessibilityDescription: "Project prototype")
        item.button?.setAccessibilityIdentifier("status-item")
        let menu = NSMenu()
        menu.delegate = self
        menu.appearance = NSAppearance(named: .aqua)
        item.menu = menu
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        actions = []
        if let active = store.active, let task = store.activeTask {
            text("\(task.name), \(store.project(task))   \(hms(store.seconds(active)))", menu)
            add("Stop tracking", menu) { self.store.stop() }
        } else {
            text("Not tracking", menu)
        }
        menu.addItem(.separator())
        text("Today   \(hm(store.total))", menu)
        for share in store.shares { text("\(share.id)   \(hm(share.seconds))", menu).indentationLevel = 1 }
        menu.addItem(.separator())
        for task in store.startable.prefix(6) {
            add(task.name, menu) { self.store.start(task.id) }.subtitle = store.project(task)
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

/// A task's project as a pull-down.
struct ProjectMenu: View {
    let selection: String?
    let choose: (String?) -> Void
    var body: some View {
        Menu { ProjectChoices(selection: selection, choose: choose) } label: { Text(selection ?? noProject) }
            .menuStyle(.button).buttonStyle(.bordered).buttonBorderShape(.capsule).controlSize(.small).fixedSize()
    }
}
struct ProjectChoices: View {
    @Environment(Store.self) private var store
    let selection: String?
    let choose: (String?) -> Void
    var body: some View {
        ForEach(store.projects, id: \.self) { name in
            Toggle(name, isOn: Binding(get: { selection == name }, set: { _ in choose(name) }))
        }
        Divider()
        Toggle(noProject, isOn: Binding(get: { selection == nil }, set: { _ in choose(nil) }))
        Divider()
        Button("New project…") { store.sheet = .project(choose) }
    }
}
