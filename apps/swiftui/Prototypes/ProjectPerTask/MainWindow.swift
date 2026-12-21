import SwiftUI
import TrackerClient

struct MainWindow: View {
    @Environment(Store.self) private var store
    var body: some View {
        HStack(spacing: 0) {
            Sidebar().frame(width: 340).background(.quinary)
            Divider()
            VStack(spacing: 0) {
                pill.padding(.vertical, Spacing.small)
                if let id = store.selected { Detail(task: store.task(id)) } else { Day() }
            }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .background(Color(nsColor: .windowBackgroundColor))
    }
    /// Stops the running task, or continues the last one.
    @ViewBuilder private var pill: some View {
        if let log = store.active ?? store.latest {
            let running = log.end == nil, task = store.task(log.taskID)
            Button { running ? store.stop() : store.start(task.id) } label: {
                HStack(spacing: Spacing.small) {
                    PillGlyph(taskID: task.id, running: running)
                    Text(task.name).lineLimit(1)
                    Text(store.project(task)).foregroundStyle(.secondary)
                    if running {
                        Text(hms(store.seconds(log))).font(TextRole.duration(.body).weight(.medium))
                    } else {
                        Text("Start").fontWeight(.medium)
                    }
                }
                .padding(.horizontal, Spacing.medium).frame(height: 34).contentShape(.capsule)
            }
            .buttonStyle(.plain).glassEffect(.regular, in: .capsule).help(running ? "Stop tracking" : "Start tracking")
            .accessibilityIdentifier("pill")
        }
    }
}

/// A dot or ring that turns into the stop or start glyph under the pointer.
private struct PillGlyph: View {
    let taskID: String
    let running: Bool
    @State private var hovered = false
    var body: some View {
        ZStack {
            if hovered {
                Circle().fill(color(taskID))
                Image(systemName: running ? "stop.fill" : "play.fill").font(TextRole.actionGlyph).foregroundStyle(.white)
            } else if running {
                Circle().fill(color(taskID)).frame(width: IconSize.marker, height: IconSize.marker)
            } else {
                Circle().strokeBorder(color(taskID), lineWidth: BorderWidth.marker)
                    .frame(width: IconSize.marker, height: IconSize.marker)
            }
        }
        .frame(width: IconSize.regular, height: IconSize.regular)
        .onHover { hovered = $0 }
    }
}

func color(_ taskID: String) -> Color { ColorRole.task(TaskColor.forTaskID(taskID)) }

private struct Sidebar: View {
    @Environment(Store.self) private var store
    @State private var hovered: String?
    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.small) {
            HStack(spacing: Spacing.medium) {
                Spacer()
                Button { store.sheet = .task(project: nil) } label: { Image(systemName: "plus") }.help("New task").accessibilityIdentifier("new-task")
                Button { store.sheet = .projects } label: { Image(systemName: "folder") }.help("Projects").accessibilityIdentifier("projects")
            }.buttonStyle(.plain).imageScale(.large).foregroundStyle(.secondary).padding(.horizontal, Spacing.small)
            summary
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(store.projects.filter(isShown), id: \.self) { section($0, project: $0) }
                    ForEach(([noProject] + store.archived).filter(isShown), id: \.self) { name in
                        if store.tasks.contains(where: { store.project($0) == name }) { section(name, project: nil) }
                    }
                }
            }
        }
        .padding(Spacing.medium)
    }

    private var summary: some View {
        VStack(alignment: .leading, spacing: Spacing.small) {
            HStack(alignment: .firstTextBaseline) {
                Image(systemName: "calendar.day.timeline.left").foregroundStyle(Color.accentColor)
                Text("Today").foregroundStyle(.secondary).accessibilityIdentifier("today")
                Text(hms(store.total)).font(TextRole.dayTotal)
                Spacer()
            }.font(TextRole.heading)
            bar
            if !store.shares.isEmpty { legend }
        }
        .padding(Spacing.small)
        .background(store.selected == nil ? AnyShapeStyle(.quaternary) : AnyShapeStyle(.clear), in: .rect(cornerRadius: CornerRadius.medium))
        .contentShape(.rect)
        .onTapGesture { store.selected = nil }
    }

    /// One segment per task, together by project, with a wider gap between projects.
    private var bar: some View {
        GeometryReader { proxy in
            let shares = store.shares
            let parts = shares.map(\.tasks.count).reduce(0, +)
            let space = max(0, proxy.size.width - CGFloat(max(0, shares.count - 1)) * 10 - CGFloat(max(0, parts - shares.count)) * 2)
            let width = { (seconds: Int) in max(4, space * CGFloat(seconds) / CGFloat(max(1, store.total))) }
            // Short times get a minimum width, so the others shrink to keep the bar inside the sidebar.
            let scale = space / max(space, 1, shares.flatMap(\.tasks).map { width($0.seconds) }.reduce(0, +))
            HStack(spacing: 10) {
                ForEach(shares) { share in
                    HStack(spacing: 2) {
                        ForEach(share.tasks, id: \.task.id) { part in
                            RoundedRectangle(cornerRadius: CornerRadius.small).fill(color(part.task.id))
                                .frame(width: width(part.seconds) * scale)
                        }
                    }
                    .opacity(isShown(share.id) ? 1 : 0.25)
                    .help("\(share.id) \(hm(share.seconds))")
                }
            }
        }.frame(height: 8)
    }

    private func isShown(_ project: String) -> Bool { store.filter == nil || store.filter == project }

    /// Today's projects in the bar's order. Clicking one shows only that project in the list, clicking it again all.
    private var legend: some View {
        HStack(spacing: Spacing.medium) {
            ForEach(store.shares.prefix(3)) { share in
                Button { store.filter = store.filter == share.id ? nil : share.id } label: {
                    HStack(spacing: Spacing.xSmall) {
                        Text(share.id).fontWeight(store.filter == share.id ? .semibold : .regular).lineLimit(1)
                        Text(hm(share.seconds)).foregroundStyle(.secondary).monospacedDigit().fixedSize()
                    }.contentShape(.rect)
                }.buttonStyle(.plain).help(store.filter == share.id ? "Show all projects" : "Show only \(share.id)")
                    .accessibilityIdentifier("legend.\(share.id)")
            }
            Spacer(minLength: 0)
            // Every project, also those without time today.
            Menu {
                Button("All projects") { store.filter = nil }
                Divider()
                ForEach(store.projects + [noProject], id: \.self) { name in
                    Toggle(name, isOn: Binding(get: { store.filter == name }, set: { store.filter = $0 ? name : nil }))
                }
            } label: {
                if store.shares.count > 3 { Text("+\(store.shares.count - 3)").foregroundStyle(.secondary) }
                Image(systemName: store.filter == nil ? "line.3.horizontal.decrease" : "line.3.horizontal.decrease.circle.fill")
            }.menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize().help("Show one project's tasks")
        }.font(TextRole.detail)
    }

    /// `project` is nil where tasks can't be added: an archived project, or none.
    private func section(_ name: String, project: String?) -> some View {
        let tasks = store.recent.filter { store.project($0) == name }
        let isCollapsed = store.collapsed.contains(name)
        let seconds = store.shares.first { $0.id == name }?.seconds ?? 0
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: Spacing.small) {
                Text(store.archived.contains(name) ? "\(name), archived" : name).font(TextRole.captionEmphasis)
                if let project {
                    Button { store.sheet = .task(project: project) } label: { Image(systemName: "plus").contentShape(.rect) }
                        .buttonStyle(.plain).imageScale(.small).help("New task in \(project)")
                }
                if isCollapsed {
                    Text(tasks.count == 1 ? "1 task" : "\(tasks.count) tasks").font(TextRole.caption).foregroundStyle(.tertiary)
                    // The running task stays noticeable while its project is closed.
                    if let task = store.activeTask, store.project(task) == name {
                        TaskIndicatorView(taskID: task.id, isRunning: true, hasTimeToday: true).help("\(task.name) is running")
                    }
                }
                Spacer()
                if seconds > 0 { Text(hm(seconds)).font(TextRole.duration(.caption)) }
                Button { toggle(name) } label: {
                    Image(systemName: "chevron.right").font(TextRole.captionEmphasis)
                        .rotationEffect(.degrees(isCollapsed ? 0 : 90))
                        .frame(width: chevronWidth, height: 20).contentShape(.rect)
                }
                .buttonStyle(.plain).opacity(tasks.isEmpty ? 0 : 1).disabled(tasks.isEmpty)
                .help(isCollapsed ? "Show tasks" : "Hide tasks")
                .accessibilityLabel(isCollapsed ? "Expand \(name)" : "Collapse \(name)")
            }
            .foregroundStyle(.secondary).padding(.horizontal, Spacing.small).frame(height: 24)
            .contentShape(.rect)
            .onTapGesture { if !tasks.isEmpty { toggle(name) } }
            .contextMenu {
                Button("Expand all") { withAnimation(.snappy(duration: 0.2)) { store.collapsed = [] } }
                Button("Collapse all") {
                    withAnimation(.snappy(duration: 0.2)) { store.collapsed = Set(store.tasks.map(store.project)) }
                }
            }
            .padding(.top, Spacing.small)
            if !isCollapsed { ForEach(tasks) { row($0) } }
        }
    }
    /// The task times leave room for the chevron, so they line up with their project's total.
    private var chevronWidth: CGFloat { 12 }
    private func toggle(_ name: String) {
        withAnimation(.snappy(duration: 0.2)) {
            if store.collapsed.remove(name) == nil { store.collapsed.insert(name) }
        }
    }

    private func row(_ task: PTask) -> some View {
        let running = store.active?.taskID == task.id, seconds = store.today(task.id)
        return HStack(spacing: Spacing.small) {
            TaskIndicatorView(taskID: task.id, isRunning: running, hasTimeToday: seconds > 0)
            VStack(alignment: .leading, spacing: Spacing.xxSmall) {
                Text(task.name).lineLimit(1).accessibilityIdentifier("row.\(task.name)")
                Text(running ? "Since \(clock(store.active!.start))" : last(task)).font(TextRole.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if hovered == task.id || store.demoHover == task.id, !running {
                Button { store.start(task.id) } label: {
                    Image(systemName: "play.fill").font(TextRole.actionGlyph).foregroundStyle(color(task.id))
                        .frame(width: IconSize.button, height: IconSize.button)
                        .background(color(task.id).opacity(Emphasis.hoverTint), in: .circle)
                }.buttonStyle(.plain).help("Start tracking").accessibilityIdentifier("play")
            } else if seconds > 0 {
                Text(hm(seconds)).font(TextRole.duration()).padding(.trailing, chevronWidth + Spacing.small)
            }
        }
        .padding(.horizontal, Spacing.small).frame(height: 42)
        .background(store.selected == task.id ? AnyShapeStyle(.quaternary) : AnyShapeStyle(.clear), in: .rect(cornerRadius: CornerRadius.medium))
        .contentShape(.rect)
        .onHover { inside in
            if inside { hovered = task.id } else if hovered == task.id { hovered = nil }
        }
        .onTapGesture { store.selected = task.id }
        .contextMenu {
            Button(running ? "Stop" : "Start") { running ? store.stop() : store.start(task.id) }
            Divider()
            Menu("Project") { ProjectChoices(selection: task.project) { store.setProject(task.id, $0) } }
        }
    }

    private func last(_ task: PTask) -> String {
        guard let start = store.logs.filter({ $0.taskID == task.id }).map(\.start).max() else { return "Never tracked" }
        return dayName(start, now: store.now)
    }
}

/// Moves a time to another task. That is also how a time gets into another project.
private struct MoveMenu: View {
    @Environment(Store.self) private var store
    let log: PLog
    var body: some View {
        Menu("Move to task") {
            ForEach(store.projects + [noProject], id: \.self) { name in
                let tasks = store.recent.filter { store.project($0) == name && $0.id != log.taskID }
                if !tasks.isEmpty {
                    Section(name) { ForEach(tasks) { task in Button(task.name) { store.move(log.id, to: task.id) } } }
                }
            }
        }
    }
}

private struct Detail: View {
    @Environment(Store.self) private var store
    let task: PTask
    var body: some View {
        let logs = store.logs.filter { $0.taskID == task.id }.sorted { $0.start > $1.start }
        let days = Dictionary(grouping: logs) { Calendar.current.startOfDay(for: $0.start) }
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: Spacing.xSmall) {
                Text(task.name).font(TextRole.display).lineLimit(1)
                HStack(spacing: Spacing.small) {
                    ProjectMenu(selection: task.project) { store.setProject(task.id, $0) }
                        .help("Moves the task with all its time").accessibilityIdentifier("task-menu")
                    if store.today(task.id) > 0 { Text("\(hm(store.today(task.id))) today") }
                }.font(TextRole.detail).foregroundStyle(.secondary)
            }.padding(Spacing.xLarge)
            Divider()
            if logs.isEmpty {
                Text("No time tracked yet").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(days.keys.sorted(by: >), id: \.self) { day in
                        HStack {
                            Text(dayName(day, now: store.now)).fontWeight(.medium)
                            Spacer()
                            Text(hm(days[day]!.map(store.seconds).reduce(0, +))).monospacedDigit().foregroundStyle(.secondary)
                        }.font(TextRole.detail).padding(.top, Spacing.large)
                        ForEach(days[day]!) { logRow($0) }
                    }
                }.padding(.horizontal, 44)
            }
        }
    }

    private func logRow(_ log: PLog) -> some View {
        let start = hour(log.start), end = hour(log.end ?? store.now)
        return HStack(spacing: Spacing.large) {
            Text("\(clock(log.start)) – \(log.end.map(clock) ?? "now")").monospacedDigit()
                .foregroundStyle(log.end == nil ? color(task.id) : .primary).frame(width: 100, alignment: .leading)
            GeometryReader { proxy in
                Capsule().fill(.quinary)
                Capsule().fill(color(task.id).opacity(Emphasis.restingBar))
                    .frame(width: max(4, proxy.size.width * (end - start) / 10))
                    .offset(x: proxy.size.width * (start - 8) / 10)
            }.frame(height: 8)
            Text(hms(store.seconds(log))).font(TextRole.duration(.body)).frame(width: 64, alignment: .trailing)
        }
        .frame(height: 28).contentShape(.rect)
        .contextMenu { MoveMenu(log: log) }
    }
}

private struct Day: View {
    @Environment(Store.self) private var store
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Today").font(TextRole.display).padding(Spacing.xLarge)
            Divider()
            HStack(alignment: .top, spacing: 0) {
                timeline.padding(Spacing.large)
                Divider()
                totals.frame(width: 240).padding(Spacing.large)
            }
        }
    }
    private var timeline: some View {
        ZStack(alignment: .topLeading) {
            ForEach(9..<20) { hour in
                HStack {
                    Text("\(hour):00").font(TextRole.duration(.caption)).foregroundStyle(.tertiary).frame(width: 36, alignment: .trailing)
                    Rectangle().fill(.quaternary).frame(height: 1)
                }.offset(y: CGFloat(hour - 9) * 52 - 6)
            }
            ForEach(store.today) { log in
                let task = store.task(log.taskID)
                HStack(alignment: .top) {
                    Rectangle().fill(color(task.id)).frame(width: 3)
                    Text(task.name).fontWeight(.medium).accessibilityIdentifier("block.\(clock(log.start))")
                    Text(store.project(task)).foregroundStyle(.secondary)
                    Spacer()
                    Text(hm(store.seconds(log))).monospacedDigit()
                }
                .font(TextRole.detail).padding(Spacing.xSmall)
                .frame(height: max(20, (hour(log.end ?? store.now) - hour(log.start)) * 52 - 2), alignment: .top)
                .background(color(task.id).opacity(Emphasis.timelineBlock), in: .rect(cornerRadius: CornerRadius.small))
                .contentShape(.rect)
                .contextMenu { MoveMenu(log: log) }
                .padding(.leading, 48).offset(y: (hour(log.start) - 9) * 52)
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
    private var totals: some View {
        VStack(alignment: .leading, spacing: Spacing.large) {
            Text("By project").font(TextRole.heading).foregroundStyle(.secondary)
            ForEach(store.shares) { share in
                VStack(alignment: .leading, spacing: Spacing.xSmall) {
                    HStack {
                        Text(share.id).font(TextRole.heading)
                        Spacer()
                        Text(hm(share.seconds)).font(TextRole.duration()).fontWeight(.semibold)
                    }
                    ForEach(share.tasks, id: \.task.id) { part in
                        HStack {
                            Circle().fill(color(part.task.id)).frame(width: 8, height: 8)
                            Text(part.task.name).lineLimit(1)
                            Spacer()
                            Text(hm(part.seconds)).monospacedDigit()
                        }.font(TextRole.detail).foregroundStyle(.secondary)
                    }
                }
            }
            Divider()
            HStack { Text("Tracked"); Spacer(); Text(hm(store.total)).monospacedDigit() }.font(TextRole.detail)
        }
    }
}
