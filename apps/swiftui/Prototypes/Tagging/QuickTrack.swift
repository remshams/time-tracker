import SwiftUI
import TrackerClient

struct QuickTrack: View {
    @Bindable var store: Store
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 0) {
            field
            Divider()
            if store.asking == nil { header; Divider() }
            list
            Divider()
            hints
        }
        .frame(width: 560)
        .glassEffect(.regular, in: .rect(cornerRadius: CornerRadius.large))
        .shadow(color: .black.opacity(0.25), radius: 24, y: 12)
        .task {
            try? await Task.sleep(for: .milliseconds(80))
            focused = true
        }
    }

    private var field: some View {
        HStack(spacing: Spacing.small) {
            Image(systemName: store.asking == nil ? "magnifyingglass" : "folder").foregroundStyle(.secondary)
            if store.option == .current {
                ProjectMenu(selection: store.current) { store.current = $0 }
            }
            TextField(prompt, text: $store.query)
                .textFieldStyle(.plain)
                .focused($focused)
                .onSubmit { store.activate() }
                .onKeyPress(.downArrow) { store.move(1); return .handled }
                .onKeyPress(.upArrow) { store.move(-1); return .handled }
                .onKeyPress(.escape) { store.escape(); return .handled }
                .onKeyPress(.tab) { store.tab(); return .handled }
            if store.option == .usual, store.isTypingProject { candidates }
        }
        .font(TextRole.prominentInput)
        .padding(.horizontal, Spacing.large)
        .padding(.vertical, Spacing.medium)
    }

    private var prompt: String {
        if let id = store.asking { return "Which project is \(store.task(id).name) for?" }
        return switch store.option {
        case .hashtags: "Start tracking a task, # for a tag"
        case .usual: "Start tracking a task, # for a project"
        default: "Start tracking a task"
        }
    }

    /// E: what the # word can mean. The first one is in effect already.
    private var candidates: some View {
        HStack(spacing: Spacing.small) {
            ForEach(store.typedProjectIsNew ? [store.typedProject!] : Array(store.candidates.prefix(3)), id: \.self) { name in
                let inEffect = name == store.typedProject
                Button {
                    store.query = [store.taskWords, "#\(name.lowercased())"].filter { !$0.isEmpty }.joined(separator: " ")
                } label: {
                    Text(store.typedProjectIsNew ? "New project \u{201C}\(name)\u{201D}" : name)
                        .padding(.horizontal, Spacing.small).padding(.vertical, Spacing.xxSmall)
                        .background(inEffect ? AnyShapeStyle(.primary.opacity(0.14)) : AnyShapeStyle(.clear), in: .capsule)
                        .foregroundStyle(inEffect ? .primary : .secondary)
                }.buttonStyle(.plain)
            }
            if store.candidates.count > 3 {
                Text("+\(store.candidates.count - 3)").foregroundStyle(.secondary)
            }
        }
        .font(TextRole.detailEmphasis)
        .fixedSize()
    }

    private var header: some View {
        HStack(spacing: Spacing.small) {
            if let active = store.active {
                TaskIndicatorView(taskID: active.taskID, isRunning: true, hasTimeToday: true)
                VStack(alignment: .leading, spacing: Spacing.xxSmall) {
                    Text(store.task(active.taskID).name).font(TextRole.heading)
                    HStack(spacing: Spacing.small) {
                        Text(hms(store.seconds(active))).font(TextRole.duration(.caption))
                        Text(headerDetail(active)).font(TextRole.caption)
                    }.foregroundStyle(.secondary)
                }
                Spacer()
                Button(store.retag.map { "Change to \($0)" } ?? "Stop", systemImage: store.retag == nil ? "stop.fill" : "arrow.turn.down.right") {
                    store.runHeader()
                }.controlSize(.small)
            } else {
                Image(systemName: "circle.dashed").foregroundStyle(.secondary).frame(width: IconSize.regular)
                Text("Not tracking").font(TextRole.heading)
                Spacer()
            }
            VStack(alignment: .trailing, spacing: Spacing.xxSmall) {
                Text("Today").font(TextRole.caption).foregroundStyle(.secondary)
                Text(hms(store.total)).font(TextRole.duration())
            }
        }
        .padding(.horizontal, Spacing.medium).padding(.vertical, Spacing.small)
        .background(highlight(store.highlight == "header"))
        .padding(.horizontal, Spacing.small).padding(.vertical, Spacing.xSmall)
    }

    private func headerDetail(_ log: PLog) -> String {
        store.option == .hashtags ? store.groups(log).joined(separator: " ") : store.groups(log)[0]
    }

    private var list: some View {
        let rows = store.rows
        let sections = Set(rows.compactMap(\.section)).count
        return ScrollView {
            VStack(spacing: 0) {
                ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                    if let section = row.section, index == 0 || rows[index - 1].section != section {
                        Text(section).font(TextRole.captionEmphasis).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, minHeight: 24, alignment: .bottomLeading)
                            .padding(.horizontal, Spacing.small)
                    }
                    rowView(row)
                }
                if rows.isEmpty { Text("No matches").foregroundStyle(.secondary).frame(height: 32) }
            }.padding(.horizontal, Spacing.small)
        }
        .frame(height: min(CGFloat(max(rows.count, 1)) * 32 + CGFloat(sections) * 24, 344))
        .padding(.vertical, Spacing.xSmall)
    }

    private func rowView(_ row: QuickRow) -> some View {
        HStack(spacing: Spacing.small) {
            if let id = row.taskID {
                TaskIndicatorView(taskID: id, isRunning: false, hasTimeToday: row.seconds > 0)
            } else {
                Image(systemName: row.symbol ?? "circle").foregroundStyle(.secondary).frame(width: IconSize.regular)
            }
            Text(row.title).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: Spacing.medium)
            if let note = row.note { Text(note).font(TextRole.caption).foregroundStyle(.secondary) }
            if let detail = row.detail {
                Text(detail).font(row.differs ? TextRole.detailEmphasis : TextRole.detail)
                    .foregroundStyle(row.differs ? .primary : .secondary)
                    .fixedSize()
            }
            Text(row.seconds > 0 ? hm(row.seconds) : "").font(TextRole.duration()).foregroundStyle(.secondary)
                .frame(width: 40, alignment: .trailing)
        }
        .padding(.horizontal, Spacing.small)
        .frame(height: 32)
        .background(highlight(store.highlight == row.id))
        .contentShape(.rect)
        .onTapGesture(perform: row.run)
    }

    private var hints: some View {
        HStack(spacing: Spacing.large) {
            if store.option == .usual, store.typedProjectIsNew, store.highlight == nil { hint("↓ return", "Create project") } else {
            hint("return", store.option == .ask && store.asking == nil ? "Choose project" : store.highlight == "header" && store.retag != nil ? "Change project" : "Start or stop")
            }
            hint("↑ ↓", "Move")
            if store.option == .current { hint("tab", "Next project") }
            if store.option == .usual { hint("#", "Project") }
            if store.option == .hashtags { hint("#", "Tag") }
            hint("esc", store.asking == nil ? "Clear or close" : "Back")
            Spacer()
        }
        .font(TextRole.caption).foregroundStyle(.secondary)
        .padding(.horizontal, Spacing.large).padding(.vertical, Spacing.small)
    }
    private func hint(_ key: String, _ text: String) -> some View {
        HStack(spacing: Spacing.xSmall) { Text(key).font(TextRole.captionEmphasis); Text(text) }
    }
    private func highlight(_ on: Bool) -> some View {
        RoundedRectangle(cornerRadius: CornerRadius.medium).fill(on ? Color.accentColor.opacity(Emphasis.pressedTint) : .clear)
    }
}

/// The projects as a pull-down, used wherever a project can be changed.
struct ProjectMenu: View {
    @Environment(Store.self) private var store
    let selection: String?
    var prefix = ""
    let choose: (String?) -> Void
    var body: some View {
        Menu {
            ProjectChoices(selection: selection, choose: choose)
        } label: {
            Text(prefix + (selection ?? noProject))
        }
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
        if store.option == .usual {
            Divider()
            Button("New project…") {
                store.newProject = choose
                store.sheet = .project
            }
        }
    }
}
