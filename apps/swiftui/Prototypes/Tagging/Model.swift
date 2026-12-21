import SwiftUI

enum Option: String, CaseIterable, Identifiable {
    case project = "A  Project per task"
    case hashtags = "B  Hashtags"
    case ask = "C  Ask on start"
    case current = "D  Current project"
    case usual = "E  Usual project, typed override"
    var id: Self { self }
}

struct PTask: Identifiable {
    let id: String
    var name: String
    /// The project this task belongs to (A), or usually runs for (E).
    var project: String?
    var tags: [String] = []
}

struct PLog: Identifiable {
    let id: Int
    var taskID: String
    var project: String?
    var start: Date
    var end: Date?
}

/// One line in Quick Track. The options differ only in which rows they build and what `run` does.
struct QuickRow: Identifiable {
    let id: String
    var section: String?
    var taskID: String?
    var title: String
    /// Project or tags shown after the name.
    var detail: String?
    /// A quiet remark before the detail.
    var note: String?
    /// The detail differs from the task's usual project, so it is drawn stronger.
    var differs = false
    var symbol: String?
    var seconds = 0
    let run: () -> Void
}

struct Share: Identifiable {
    let id: String
    let seconds: Int
    let tasks: [(task: PTask, seconds: Int)]
}

let noProject = "No project"

@Observable final class Store {
    var option: Option { didSet { reset() } }
    var projects = ["Acme", "Globex", "Internal", "Northwind shop"]
    var tasks: [PTask] = []
    var logs: [PLog] = []
    var now: Date
    var selected: String? = "t1"
    var filter: String?
    var current: String? = "Acme"

    var quickOpen = false
    var query = "" { didSet { if query != oldValue { highlight = defaultHighlight } } }
    var highlight: String?
    /// C: the task whose project Quick Track asks for.
    var asking: String?

    @ObservationIgnored private var base: Date
    private let launched = Date()

    /// Archived projects keep their time but can't be chosen any more.
    var archived: [String] = []
    var sheet: Sheet?
    /// The video shows a row as hovered without moving the real pointer.
    var demoHover: String?
    /// Receives the name entered in the New project dialog.
    @ObservationIgnored var newProject: ((String?) -> Void)?

    enum Sheet: String, Identifiable {
        case task, project, projects
        var id: Self { self }
    }

    init(option: Option) {
        self.option = option
        // 16:42 today, so the fixture day always looks the same.
        base = Calendar.current.date(bySettingHour: 16, minute: 42, second: 10, of: Date())!
        now = base
        reset()
    }

    /// The video starts at 14:00 with nothing running.
    func startDemoDay() {
        base = Calendar.current.date(bySettingHour: 14, minute: 0, second: 0, of: base)!.addingTimeInterval(-Date().timeIntervalSince(launched))
        tick()
        logs.removeAll { ($0.end ?? .distantFuture) > now }
        selected = nil
    }
    func skip(minutes: Int) {
        base += Double(minutes) * 60
        tick()
    }

    func tick() { now = base.addingTimeInterval(Date().timeIntervalSince(launched)) }

    func reset() {
        (projects, archived) = (["Acme", "Globex", "Internal", "Northwind shop"], [])
        tasks = [
            PTask(id: "t1", name: "Checkout redesign", project: "Acme", tags: ["acme", "design"]),
            PTask(id: "t2", name: "Code review", project: "Acme", tags: ["acme", "globex"]),
            PTask(id: "t3", name: "Team sync and planning", project: "Internal", tags: ["internal", "meeting"]),
            PTask(id: "t4", name: "Invoice export for the quarterly finance report", project: "Globex", tags: ["globex"]),
            PTask(id: "t5", name: "Support inbox", project: "Globex", tags: ["globex", "support"]),
            PTask(id: "t6", name: "Database migration", project: "Acme", tags: ["acme"]),
            PTask(id: "t7", name: "Hiring interviews", project: nil, tags: ["meeting"]),
        ]
        func at(_ day: Int, _ hour: Int, _ minute: Int) -> Date {
            Calendar.current.date(bySettingHour: hour, minute: minute, second: 0, of: base)!
                .addingTimeInterval(Double(day) * 86400)
        }
        func log(_ id: Int, _ task: String, _ project: String?, _ day: Int, _ from: (Int, Int), _ to: (Int, Int)?) -> PLog {
            PLog(id: id, taskID: task, project: project, start: at(day, from.0, from.1), end: to.map { at(day, $0.0, $0.1) })
        }
        logs = [
            log(1, "t1", "Acme", 0, (15, 30), nil),
            log(2, "t1", "Acme", 0, (13, 57), (14, 51)),
            log(3, "t2", "Globex", 0, (13, 12), (13, 57)),
            log(4, "t3", "Internal", 0, (11, 42), (12, 27)),
            log(5, "t1", "Acme", 0, (10, 12), (11, 42)),
            log(6, "t3", "Internal", 0, (9, 27), (10, 12)),
            log(7, "t2", "Acme", -1, (15, 10), (16, 40)),
            log(8, "t4", "Globex", -1, (13, 0), (15, 0)),
            log(9, "t2", "Acme", -1, (9, 30), (10, 15)),
            log(10, "t5", "Globex", -2, (9, 0), (10, 0)),
            log(11, "t2", "Globex", -3, (14, 0), (15, 30)),
            log(12, "t2", "Acme", -3, (10, 0), (11, 0)),
            log(13, "t6", "Acme", -6, (10, 0), (12, 0)),
        ]
        if option == .project {
            // One project per task means one "Code review" for each project.
            tasks.insert(PTask(id: "t9", name: "Code review", project: "Globex"), at: 2)
            for index in logs.indices where logs[index].taskID == "t2" && logs[index].project == "Globex" {
                logs[index].taskID = "t9"
            }
        }
        (selected, filter, current) = ("t1", nil, "Acme")
        closeQuick()
    }

    // MARK: Reading

    var active: PLog? { logs.first { $0.end == nil } }
    func task(_ id: String) -> PTask { tasks.first { $0.id == id }! }
    func seconds(_ log: PLog) -> Int { Int((log.end ?? now).timeIntervalSince(log.start)) }
    var today: [PLog] { logs.filter { Calendar.current.isDate($0.start, inSameDayAs: now) } }
    func today(_ id: String) -> Int { today.filter { $0.taskID == id }.map(seconds).reduce(0, +) }
    var total: Int { today.map(seconds).reduce(0, +) }

    /// What a worklog counts towards. With tags that can be several things, so the parts don't add up to the total.
    func groups(_ log: PLog) -> [String] {
        switch option {
        case .project: [task(log.taskID).project ?? noProject]
        case .hashtags: task(log.taskID).tags.map { "#\($0)" }
        default: [log.project ?? noProject]
        }
    }

    var shares: [Share] {
        Set(today.flatMap(groups)).map { name in
            let part = today.filter { groups($0).contains(name) }
            let tasks = Set(part.map(\.taskID)).map { id in
                (task: task(id), seconds: part.filter { $0.taskID == id }.map(seconds).reduce(0, +))
            }
            return Share(id: name, seconds: part.map(seconds).reduce(0, +), tasks: tasks.sorted { $0.seconds > $1.seconds })
        }.sorted { ($0.seconds, $1.id) > ($1.seconds, $0.id) }
    }

    /// Newest work first, like the app.
    var recent: [PTask] {
        tasks.sorted { left, right in
            (logs.filter { $0.taskID == left.id }.map(\.start).max() ?? .distantPast)
                > (logs.filter { $0.taskID == right.id }.map(\.start).max() ?? .distantPast)
        }
    }

    /// A task's time today, for one project when it's given.
    func today(_ id: String, for project: String) -> Int {
        today.filter { $0.taskID == id && groups($0) == [project] }.map(seconds).reduce(0, +)
    }

    func lastProject(_ id: String) -> String? {
        logs.filter { $0.taskID == id }.max { $0.start < $1.start }?.project ?? task(id).project
    }

    /// E: the projects Quick Track lists for a task: its usual one, then up to two others from the last two weeks.
    func offeredProjects(_ task: PTask) -> [String] {
        let usual = task.project ?? noProject
        var others: [String] = []
        for log in logs.sorted(by: { $0.start > $1.start })
        where log.taskID == task.id && log.start > now.addingTimeInterval(-14 * 86400) {
            let name = log.project ?? noProject
            if name != usual, !others.contains(name) { others.append(name) }
        }
        return [usual] + others.prefix(2)
    }

    /// Whether the sidebar shows the task while a filter is on: it belongs there, or it has time there.
    func matchesFilter(_ task: PTask) -> Bool {
        guard let filter else { return true }
        if option == .hashtags { return task.tags.contains { "#\($0)" == filter } }
        return (task.project ?? noProject) == filter || logs.contains { $0.taskID == task.id && groups($0) == [filter] }
    }

    // MARK: Writing

    func start(_ id: String, project: String?) {
        stop()
        logs.insert(PLog(id: (logs.map(\.id).max() ?? 0) + 1, taskID: id, project: project, start: now, end: nil), at: 0)
        selected = id
        closeQuick()
    }

    func stop() {
        if let index = logs.firstIndex(where: { $0.end == nil }) { logs[index].end = now }
    }

    func create(_ name: String, project: String?, tags: [String] = []) {
        let id = "n\(tasks.count)"
        tasks.append(PTask(id: id, name: name, project: project, tags: tags))
        start(id, project: project)
    }

    func addTask(_ name: String, project: String?) {
        let id = "n\(tasks.count)"
        tasks.append(PTask(id: id, name: name, project: project))
        selected = id
    }

    func rename(_ old: String, to new: String) {
        guard !new.isEmpty, !(projects + archived).contains(new), let index = projects.firstIndex(of: old) else { return }
        projects[index] = new
        for index in tasks.indices where tasks[index].project == old { tasks[index].project = new }
        for index in logs.indices where logs[index].project == old { logs[index].project = new }
        if filter == old { filter = new }
    }

    func addProject(_ name: String) -> String? {
        if name == noProject { return nil }
        let name = name.prefix(1).uppercased() + name.dropFirst()
        if !projects.contains(name) { projects.append(name) }
        return name
    }

    /// E: the first project given to a task without one becomes its usual project. Later ones apply to that time only.
    func startUsual(_ id: String, project: String?) {
        if task(id).project == nil { setUsual(id, project) }
        start(id, project: project)
    }

    func setUsual(_ id: String, _ project: String?) {
        guard let index = tasks.firstIndex(where: { $0.id == id }) else { return }
        tasks[index].project = project
    }

    func setProject(log id: Int, _ project: String?) {
        guard let index = logs.firstIndex(where: { $0.id == id }) else { return }
        logs[index].project = project
        // Like the first start: a task without a usual project learns it from the correction.
        if option == .usual, task(logs[index].taskID).project == nil { setUsual(logs[index].taskID, project) }
    }

    func closeQuick() {
        quickOpen = false
        asking = nil
        query = ""
        highlight = nil
    }
}

func clock(_ date: Date) -> String {
    let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
    return String(format: "%d:%02d", parts.hour!, parts.minute!)
}
func hm(_ seconds: Int) -> String { "\(seconds / 3600):\(String(format: "%02d", seconds / 60 % 60))" }
func hms(_ seconds: Int) -> String { "\(hm(seconds)):\(String(format: "%02d", seconds % 60))" }
/// Names that contain the text come before names that only contain its letters. Otherwise "code" finds "CheckOut reDEsign".
func ranked(_ needle: String, _ tasks: [PTask]) -> [PTask] {
    let found = tasks.filter { fuzzy(needle, $0.name) }
    let contains = { (task: PTask) in needle.isEmpty || task.name.localizedCaseInsensitiveContains(needle) }
    return found.filter(contains) + found.filter { !contains($0) }
}
func fuzzy(_ needle: String, _ text: String) -> Bool {
    var rest = text.lowercased()[...]
    for character in needle.lowercased() where character != " " {
        guard let index = rest.firstIndex(of: character) else { return false }
        rest = rest[rest.index(after: index)...]
    }
    return true
}
