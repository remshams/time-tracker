import SwiftUI
import TrackerClient

struct QuickTrack: View {
    @Bindable var store: Store
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 0) {
            field
            Divider()
            header
            Divider()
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
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("Start tracking a task, # for a project", text: $store.query)
                .textFieldStyle(.plain)
                .focused($focused)
                .onSubmit { store.activate() }
                .onKeyPress(.downArrow) { store.move(1); return .handled }
                .onKeyPress(.upArrow) { store.move(-1); return .handled }
                .onKeyPress(.escape) { store.escape(); return .handled }
            if store.isTypingProject { candidates }
        }
        .font(TextRole.prominentInput)
        .padding(.horizontal, Spacing.large)
        .padding(.vertical, Spacing.medium)
    }

    /// What the # word can mean. The first one is in effect already.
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
            if store.candidates.count > 3 { Text("+\(store.candidates.count - 3)").foregroundStyle(.secondary) }
        }
        .font(TextRole.detailEmphasis).fixedSize()
    }

    private var header: some View {
        HStack(spacing: Spacing.small) {
            if let active = store.active {
                let task = store.task(active.taskID)
                TaskIndicatorView(taskID: task.id, isRunning: true, hasTimeToday: true)
                VStack(alignment: .leading, spacing: Spacing.xxSmall) {
                    Text(task.name).font(TextRole.heading).lineLimit(1)
                    HStack(spacing: Spacing.small) {
                        Text(hms(store.seconds(active))).font(TextRole.duration(.caption))
                        Text(store.project(task)).font(TextRole.caption)
                    }.foregroundStyle(.secondary)
                }
                Spacer()
                Button("Stop", systemImage: "stop.fill") { store.stop(); store.closeQuick() }.controlSize(.small)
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

    private var list: some View {
        let rows = store.rows
        let sections = Set(rows.compactMap(\.section)).count
        return ScrollViewReader { proxy in
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                        if let section = row.section, index == 0 || rows[index - 1].section != section {
                            Text(section).font(TextRole.captionEmphasis).foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, minHeight: 24, alignment: .bottomLeading)
                                .padding(.horizontal, Spacing.small)
                        }
                        rowView(row).id(row.id)
                    }
                    if rows.isEmpty {
                        Text(store.typedProjectIsNew ? "Type a task name before the # to create both" : "No other tasks here")
                            .foregroundStyle(.secondary).frame(height: 32)
                    }
                }.padding(.horizontal, Spacing.small)
            }
            .onChange(of: store.highlight) { if let id = store.highlight { proxy.scrollTo(id) } }
        }
        .frame(height: min(CGFloat(max(rows.count, 1)) * 32 + CGFloat(sections) * 24, 368))
        .padding(.vertical, Spacing.xSmall)
    }

    private func rowView(_ row: QuickRow) -> some View {
        HStack(spacing: Spacing.small) {
            if let id = row.taskID {
                TaskIndicatorView(taskID: id, isRunning: false, hasTimeToday: row.seconds > 0)
            } else {
                Image(systemName: "plus.circle").foregroundStyle(.secondary).frame(width: IconSize.regular)
            }
            Text(row.title).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: Spacing.medium)
            if let detail = row.detail { Text(detail).font(TextRole.detail).foregroundStyle(.secondary).fixedSize() }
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
            if store.highlight == "header" {
                hint("return", "Stop")
            } else if let row = store.rows.first(where: { $0.id == store.highlight }) {
                hint("return", row.taskID == nil ? "Create and start" : "Start")
            } else if store.typedProjectIsNew, !store.taskWords.isEmpty {
                hint("↓ return", "Create project and task")
            } else if store.active != nil {
                hint("↑ return", "Stop")
            }
            hint("↑ ↓", "Move")
            hint("#", "Project")
            hint("esc", store.query.isEmpty ? "Close" : "Clear")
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
