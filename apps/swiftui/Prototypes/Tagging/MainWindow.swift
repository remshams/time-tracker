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
    private var pill: some View {
        HStack(spacing: Spacing.small) {
            if let active = store.active {
                Button { store.stop() } label: {
                    HStack(spacing: Spacing.small) {
                        PillGlyph(taskID: active.taskID, running: true)
                        Text(store.task(active.taskID).name)
                    }.contentShape(.rect)
                }.buttonStyle(.plain).accessibilityIdentifier("pill")
                if store.option == .usual {
                    LogProject(log: active).accessibilityIdentifier("pill.project")
                } else if store.option != .hashtags {
                    Text(store.groups(active)[0]).foregroundStyle(.secondary)
                }
                Text(hms(store.seconds(active))).font(TextRole.duration(.body).weight(.medium))
            } else if let last = store.logs.max(by: { $0.start < $1.start }) {
                // Continues the last time, with the project it had.
                Button { store.start(last.taskID, project: last.project) } label: {
                    HStack(spacing: Spacing.small) {
                        PillGlyph(taskID: last.taskID, running: false)
                        Text(store.task(last.taskID).name)
                        Text(last.project ?? noProject).foregroundStyle(.secondary)
                        Text("Start").fontWeight(.medium)
                    }.contentShape(.rect)
                }.buttonStyle(.plain).accessibilityIdentifier("pill")
            }
        }
        .padding(.horizontal, Spacing.medium).frame(height: 34).glassEffect(.regular, in: .capsule)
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

/// A time's project as a menu, the one way to correct it in the pill, the history and the timeline. It is bold where it
/// isn't the task's usual project.
struct LogProject: View {
    @Environment(Store.self) private var store
    let log: PLog
    var body: some View {
        let usual = log.project == store.tasks.first { $0.id == log.taskID }?.project
        Menu {
            ProjectChoices(selection: log.project) { store.setProject(log: log.id, $0) }
        } label: {
            HStack(spacing: 3) {
                Text(log.project ?? noProject).fontWeight(usual ? .regular : .semibold)
                    .foregroundStyle(usual ? .secondary : .primary)
                Image(systemName: "chevron.down").imageScale(.small).foregroundStyle(.tertiary)
            }.contentShape(.rect)
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        .help("Change this time's project")
    }
}

func color(_ taskID: String) -> Color { ColorRole.task(TaskColor.forTaskID(taskID)) }

private struct Sidebar: View {
    @Environment(Store.self) private var store
    @State private var hovered: String?
    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.small) {
            if store.option == .usual {
                HStack(spacing: Spacing.medium) {
                    Spacer()
                    Button { store.sheet = .task } label: { Image(systemName: "plus") }
                        .help("New task").accessibilityIdentifier("new-task")
                    Button { store.sheet = .projects } label: { Image(systemName: "folder") }
                        .help("Projects").accessibilityIdentifier("projects")
                }.buttonStyle(.plain).imageScale(.large).foregroundStyle(.secondary).padding(.horizontal, Spacing.small)
            }
            if store.option == .current {
                HStack {
                    Text("Tracking for").foregroundStyle(.secondary)
                    ProjectMenu(selection: store.current) { store.current = $0 }
                }.font(TextRole.detail)
            }
            summary
            if store.option == .hashtags { tagFilter }
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if store.option == .project {
                        ForEach(store.projects + [noProject], id: \.self) { name in
                            section(name, store.recent.filter { ($0.project ?? noProject) == name })
                        }
                    } else {
                        ForEach(store.recent.filter(store.matchesFilter)) { row($0) }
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
            }
            .font(TextRole.heading)
            .contentShape(.rect)
            .onTapGesture { store.selected = nil }
            bar
            if store.option == .usual { legend }
        }
        .padding(Spacing.small)
        .background(store.selected == nil ? AnyShapeStyle(.quinary) : AnyShapeStyle(.clear), in: .rect(cornerRadius: CornerRadius.medium))
    }

    /// One segment per task. In E the segments sit together by project, with a wider gap between projects.
    private var bar: some View {
        GeometryReader { proxy in
            let grouped = store.option == .usual
            let groups = grouped ? store.shares.map { (id: $0.id, tasks: $0.tasks) }
                : [(id: "all", tasks: store.recent.map { (task: $0, seconds: store.today($0.id)) }.filter { $0.seconds > 0 })]
            let parts = groups.map(\.tasks.count).reduce(0, +)
            let space = proxy.size.width - CGFloat(groups.count - 1) * 10 - CGFloat(parts - groups.count) * 2
            let width = { (seconds: Int) in max(4, space * CGFloat(seconds) / CGFloat(max(1, store.total))) }
            // Short times get a minimum width, so the others shrink to keep the bar inside the sidebar.
            let scale = space / max(space, groups.flatMap(\.tasks).map { width($0.seconds) }.reduce(0, +))
            HStack(spacing: 10) {
                ForEach(groups, id: \.id) { group in
                    HStack(spacing: 2) {
                        ForEach(group.tasks, id: \.task.id) { part in
                            RoundedRectangle(cornerRadius: CornerRadius.small).fill(color(part.task.id))
                                .frame(width: width(part.seconds) * scale)
                        }
                    }
                    .opacity(store.filter == nil || store.filter == group.id || !grouped ? 1 : 0.25)
                }
            }
        }.frame(height: 8)
    }

    /// Today's projects in the bar's order. Clicking one filters the list.
    private var legend: some View {
        HStack(spacing: Spacing.medium) {
            ForEach(store.shares.prefix(3)) { share in
                Button {
                    store.filter = store.filter == share.id ? nil : share.id
                } label: {
                    HStack(spacing: Spacing.xSmall) {
                        Text(share.id).fontWeight(store.filter == share.id ? .semibold : .regular)
                        Text(hm(share.seconds)).foregroundStyle(.secondary).monospacedDigit()
                    }
                }.buttonStyle(.plain).accessibilityIdentifier("legend.\(share.id)")
            }
            Spacer()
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

    private var tagFilter: some View {
        HStack(spacing: Spacing.xSmall) {
            ForEach(Array(Set(store.tasks.flatMap(\.tags))).sorted(), id: \.self) { tag in
                Button("#\(tag)") { store.filter = store.filter == "#\(tag)" ? nil : "#\(tag)" }
                    .buttonStyle(.plain)
                    .padding(.horizontal, 5).padding(.vertical, Spacing.xxSmall)
                    .fixedSize()
                    .background(.primary.opacity(store.filter == "#\(tag)" ? 0.2 : 0.06), in: .capsule)
            }
        }.font(TextRole.caption)
    }

    private func section(_ name: String, _ tasks: [PTask]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(name).font(TextRole.captionEmphasis)
                Spacer()
                let seconds = store.shares.first { $0.id == name }?.seconds ?? 0
                if seconds > 0 { Text(hm(seconds)).font(TextRole.duration(.caption)) }
            }
            .foregroundStyle(.secondary).padding(.horizontal, Spacing.small).padding(.top, Spacing.medium)
            ForEach(tasks) { row($0) }
        }
    }

    private func row(_ task: PTask) -> some View {
        // Under a filter, only time for that project counts as running.
        let running = store.active?.taskID == task.id
            && (store.option != .usual || store.filter == nil || store.active?.project ?? noProject == store.filter)
        let seconds = store.filter != nil && store.option == .usual ? store.today(task.id, for: store.filter!) : store.today(task.id)
        return HStack(spacing: Spacing.small) {
            TaskIndicatorView(taskID: task.id, isRunning: running, hasTimeToday: store.today(task.id) > 0)
            VStack(alignment: .leading, spacing: Spacing.xxSmall) {
                Text(task.name).lineLimit(1).accessibilityIdentifier("row.\(task.name)")
                HStack(spacing: Spacing.small) {
                    if store.option == .hashtags { Text(task.tags.map { "#\($0)" }.joined(separator: " ")) }
                    if store.option == .usual {
                        usualSubtitle(task, running: running)
                    } else {
                        Text(running ? "Running since \(clock(store.active!.start))" : last(task))
                    }
                }.font(TextRole.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            if store.option == .usual, hovered == task.id || store.demoHover == task.id, store.active?.taskID != task.id {
                Button { store.startUsual(task.id, project: task.project) } label: {
                    Image(systemName: "play.fill").font(TextRole.actionGlyph).foregroundStyle(color(task.id))
                        .frame(width: IconSize.button, height: IconSize.button)
                        .background(color(task.id).opacity(Emphasis.hoverTint), in: .circle)
                }
                .buttonStyle(.plain).help("Start tracking for \(task.project ?? "no project")")
                .accessibilityIdentifier("play")
            } else if seconds > 0 {
                Text(hm(seconds)).font(TextRole.duration())
            }
        }
        .padding(.horizontal, Spacing.small).frame(height: 46)
        .background(store.selected == task.id ? AnyShapeStyle(.quaternary) : AnyShapeStyle(.clear), in: .rect(cornerRadius: CornerRadius.medium))
        .contentShape(.rect)
        .onHover { inside in
            if inside { hovered = task.id } else if hovered == task.id { hovered = nil }
        }
        .onTapGesture { store.selected = task.id }
        .contextMenu {
            if store.option == .project || store.option == .usual {
                if store.option == .usual {
                    Menu("Start for") {
                        ForEach(store.projects, id: \.self) { name in
                            Button(name) { store.startUsual(task.id, project: name) }
                        }
                    }
                }
                Menu(store.option == .project ? "Project" : "Usual project") {
                    ProjectChoices(selection: task.project) { store.setUsual(task.id, $0) }
                }
            }
        }
    }

    /// E: "Acme  Yesterday", or "Globex  Today, usually Acme" when the latest time went elsewhere.
    @ViewBuilder private func usualSubtitle(_ task: PTask, running: Bool) -> some View {
        let logs = store.logs.filter { $0.taskID == task.id && (store.filter == nil || store.groups($0) == [store.filter!]) }
        let latest = logs.max { $0.start < $1.start }
        let usual = task.project ?? noProject
        let project = latest.map { $0.project ?? noProject } ?? usual
        Text(project).fontWeight(project == usual ? .medium : .bold)
        let time = latest.map { $0.end == nil ? "Since \(clock($0.start))" : dayName($0.start, now: store.now) } ?? "Never"
        Text(project == usual ? time : "\(time), usually \(usual)")
    }

    private func last(_ task: PTask) -> String {
        guard let start = store.logs.filter({ $0.taskID == task.id }).map(\.start).max() else { return "Never" }
        return dayName(start, now: store.now)
    }
}

func dayName(_ date: Date, now: Date) -> String {
    let days = Calendar.current.dateComponents([.day], from: Calendar.current.startOfDay(for: date), to: now).day ?? 0
    return days == 0 ? "Today" : days == 1 ? "Yesterday" : "\(days) days ago"
}

private struct Detail: View {
    @Environment(Store.self) private var store
    let task: PTask
    var body: some View {
        let logs = store.logs.filter { $0.taskID == task.id }.sorted { $0.start > $1.start }
        let days = Dictionary(grouping: logs) { Calendar.current.startOfDay(for: $0.start) }
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: Spacing.xSmall) {
                    Text(task.name).font(TextRole.display).lineLimit(1)
                    HStack(spacing: Spacing.small) {
                        switch store.option {
                        case .project: ProjectMenu(selection: task.project) { store.setUsual(task.id, $0) }
                        case .usual: ProjectMenu(selection: task.project, prefix: "Usually ") { store.setUsual(task.id, $0) }
                                .accessibilityIdentifier("usual")
                                .help("New times start with this project. Past times keep theirs.")
                        case .hashtags:
                            ForEach(task.tags, id: \.self) {
                                Text("#\($0)").padding(.horizontal, 6).padding(.vertical, 2).background(.quinary, in: .capsule)
                            }
                            Image(systemName: "plus")
                        default: EmptyView()
                        }
                        if store.today(task.id) > 0 { Text("\(hm(store.today(task.id))) today") }
                    }.font(TextRole.detail).foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: "pencil").foregroundStyle(.secondary)
                Image(systemName: "archivebox").foregroundStyle(.secondary)
            }.padding(Spacing.xLarge)
            Divider()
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
            project(log).accessibilityIdentifier("log.\(clock(log.start))")
            Text(hms(store.seconds(log))).font(TextRole.duration(.body)).frame(width: 64, alignment: .trailing)
        }
        .frame(height: 28)
        .contentShape(.rect)
        .contextMenu {
            if store.option != .project && store.option != .hashtags {
                Menu("Project") { ProjectChoices(selection: log.project) { store.setProject(log: log.id, $0) } }
            }
        }
    }

    /// C and D name the project on every row. E names it only where it isn't the usual one.
    @ViewBuilder private func project(_ log: PLog) -> some View {
        switch store.option {
        case .ask, .current: Text(log.project ?? noProject).font(TextRole.detail).foregroundStyle(.secondary).frame(width: 70, alignment: .leading)
        case .usual: LogProject(log: log).font(TextRole.detail).frame(width: 100, alignment: .leading)
        default: EmptyView()
        }
    }
}

func hour(_ date: Date) -> Double {
    let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
    return Double(parts.hour!) + Double(parts.minute!) / 60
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
                HStack { Text("\(hour):00").font(TextRole.duration(.caption)).foregroundStyle(.tertiary).frame(width: 36, alignment: .trailing); Rectangle().fill(.quaternary).frame(height: 1) }
                    .offset(y: CGFloat(hour - 9) * 52 - 6)
            }
            ForEach(store.today) { log in
                let top = (hour(log.start) - 9) * 52
                HStack(alignment: .top) {
                    Rectangle().fill(color(log.taskID)).frame(width: 3)
                    Text(store.task(log.taskID).name).fontWeight(.medium)
                    if store.option == .usual { LogProject(log: log) } else {
                        Text(store.groups(log).joined(separator: " ")).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text(hm(store.seconds(log))).monospacedDigit()
                }
                .font(TextRole.detail).padding(Spacing.xSmall)
                .frame(height: max(20, (hour(log.end ?? store.now) - hour(log.start)) * 52 - 2), alignment: .top)
                .background(color(log.taskID).opacity(Emphasis.timelineBlock), in: .rect(cornerRadius: CornerRadius.small))
                .padding(.leading, 48).offset(y: top)
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
    private var totals: some View {
        VStack(alignment: .leading, spacing: Spacing.large) {
            Text(store.option == .hashtags ? "By tag" : "By project").font(TextRole.heading).foregroundStyle(.secondary)
            ForEach(store.shares) { share in
                VStack(alignment: .leading, spacing: Spacing.xSmall) {
                    HStack { Text(share.id).font(TextRole.heading); Spacer(); Text(hm(share.seconds)).font(TextRole.duration()).fontWeight(.semibold) }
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
