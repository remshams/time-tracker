import SwiftUI

struct PTask: Identifiable {
    let id: String
    var name: String
    /// All of the task's time counts for this project.
    var project: String?
}

/// A worklog has no project of its own. It counts for its task's project.
struct PLog: Identifiable {
    let id: Int
    var taskID: String
    var start: Date
    var end: Date?
}

struct Share: Identifiable {
    let id: String
    let seconds: Int
    let tasks: [(task: PTask, seconds: Int)]
}

let noProject = "No project"

@Observable final class Store {
    var projects = ["Acme", "Globex", "Internal", "Northwind shop"]
    /// Archived projects keep their tasks and time but can't be chosen any more.
    var archived: [String] = []
    var tasks: [PTask]
    var logs: [PLog]
    var now: Date
    /// The task on show, or nil for the day view.
    var selected: String? = "t1"
    /// The only project the sidebar shows, or nil for all of them.
    var filter: String? { didSet { if let filter { collapsed.remove(filter) } } }
    /// The projects whose tasks the sidebar hides.
    var collapsed: Set<String> = []

    var quickOpen = false
    var query = "" { didSet { if query != oldValue { highlight = defaultHighlight } } }
    var highlight: String?

    enum Sheet {
        case task(project: String?)
        /// Asks for a name and hands the new project to the menu that wanted one.
        case project((String?) -> Void)
        case projects
    }
    var sheet: Sheet?

    /// The video shows a row as hovered without moving the real pointer.
    var demoHover: String?

    @ObservationIgnored private var base: Date
    @ObservationIgnored private let launched = Date()

    init() {
        // 16:42 today, so the sample day always looks the same.
        let base = Calendar.current.date(bySettingHour: 16, minute: 42, second: 10, of: Date())!
        func log(_ id: Int, _ task: String, _ day: Int, _ from: (Int, Int), _ to: (Int, Int)?) -> PLog {
            func at(_ time: (Int, Int)) -> Date {
                let date = Calendar.current.date(byAdding: .day, value: day, to: base)!
                return Calendar.current.date(bySettingHour: time.0, minute: time.1, second: 0, of: date)!
            }
            return PLog(id: id, taskID: task, start: at(from), end: to.map(at))
        }
        self.base = base
        now = base
        tasks = [
            PTask(id: "t1", name: "Checkout redesign", project: "Acme"),
            // The same work for two projects takes two tasks.
            PTask(id: "t2", name: "Code review", project: "Acme"),
            PTask(id: "t8", name: "Code review", project: "Globex"),
            PTask(id: "t3", name: "Team sync and planning", project: "Internal"),
            PTask(id: "t4", name: "Invoice export for the quarterly finance report", project: "Globex"),
            PTask(id: "t5", name: "Support inbox", project: "Globex"),
            PTask(id: "t6", name: "Database migration", project: "Acme"),
            PTask(id: "t7", name: "Hiring interviews", project: nil),
        ]
        logs = [
            log(1, "t1", 0, (15, 30), nil),
            log(2, "t1", 0, (13, 57), (14, 51)),
            log(3, "t8", 0, (13, 12), (13, 57)),
            log(4, "t3", 0, (11, 42), (12, 27)),
            log(5, "t1", 0, (10, 12), (11, 42)),
            log(6, "t3", 0, (9, 27), (10, 12)),
            log(7, "t2", -1, (15, 10), (16, 40)),
            log(8, "t4", -1, (13, 0), (15, 0)),
            log(9, "t2", -1, (9, 30), (10, 15)),
            log(10, "t5", -2, (9, 0), (10, 0)),
            log(11, "t8", -3, (14, 0), (15, 30)),
            log(12, "t2", -3, (10, 0), (11, 0)),
            log(13, "t6", -6, (10, 0), (12, 0)),
        ]
    }

    /// The video starts at 14:00 with nothing running.
    func startDemoDay() {
        base = Calendar.current.date(bySettingHour: 14, minute: 0, second: 0, of: base)!
        tick()
        logs.removeAll { ($0.end ?? .distantFuture) > now }
        selected = nil
    }
    func skip(minutes: Int) {
        base += Double(minutes) * 60
        tick()
    }
    func tick() { now = base.addingTimeInterval(Date().timeIntervalSince(launched)) }

    // MARK: Reading

    var active: PLog? { logs.first { $0.end == nil } }
    var activeTask: PTask? { active.map { task($0.taskID) } }
    var latest: PLog? { logs.max { $0.start < $1.start } }
    func task(_ id: String) -> PTask { tasks.first { $0.id == id }! }
    func project(_ task: PTask) -> String { task.project ?? noProject }
    func seconds(_ log: PLog) -> Int { Int((log.end ?? now).timeIntervalSince(log.start)) }
    var today: [PLog] { logs.filter { Calendar.current.isDate($0.start, inSameDayAs: now) } }
    func today(_ id: String) -> Int { today.filter { $0.taskID == id }.map(seconds).reduce(0, +) }
    var total: Int { today.map(seconds).reduce(0, +) }

    /// Today's time by project, most first.
    var shares: [Share] {
        Dictionary(grouping: tasks.map { (task: $0, seconds: today($0.id)) }.filter { $0.seconds > 0 }) { project($0.task) }
            .map { name, parts in
                Share(id: name, seconds: parts.map(\.seconds).reduce(0, +), tasks: parts.sorted { $0.seconds > $1.seconds })
            }
            .sorted { ($0.seconds, $1.id) > ($1.seconds, $0.id) }
    }

    /// Newest work first, like the app. New tasks without time come last.
    var recent: [PTask] {
        let last = Dictionary(logs.map { ($0.taskID, $0.start) }, uniquingKeysWith: max)
        return tasks.sorted { (last[$0.id] ?? .distantPast) > (last[$1.id] ?? .distantPast) }
    }

    /// The tasks Quick Track and the menu bar offer to start. Archived projects stay out of the way.
    var startable: [PTask] {
        recent.filter { $0.id != active?.taskID && !archived.contains(project($0)) }
    }

    // MARK: Writing

    func start(_ id: String) {
        stop()
        logs.insert(PLog(id: (logs.map(\.id).max() ?? 0) + 1, taskID: id, start: now, end: nil), at: 0)
        selected = id
        showProject(of: id)
        closeQuick()
    }

    func stop() {
        if let index = logs.firstIndex(where: { $0.end == nil }) { logs[index].end = now }
    }

    @discardableResult func addTask(_ name: String, project: String?) -> String {
        let id = "n\(tasks.count)"
        tasks.append(PTask(id: id, name: name, project: project))
        selected = id
        showProject(of: id)
        collapsed.remove(project ?? noProject)
        return id
    }

    /// Moves the task and with it all its time, also the earlier one.
    func setProject(_ id: String, _ project: String?) {
        guard let index = tasks.firstIndex(where: { $0.id == id }) else { return }
        tasks[index].project = project
        showProject(of: id)
    }
    /// A task just started, added or moved must not disappear behind the filter.
    private func showProject(of id: String) {
        if let filter, filter != project(task(id)) { self.filter = nil }
    }

    /// Corrects a time that was tracked for the wrong task, and so for the wrong project.
    func move(_ log: Int, to task: String) {
        guard let index = logs.firstIndex(where: { $0.id == log }) else { return }
        logs[index].taskID = task
    }

    func addProject(_ name: String) -> String? {
        if name == noProject { return nil }
        if let known = (projects + archived).first(where: { $0.lowercased() == name.lowercased() }) {
            if archived.contains(known) { unarchive(known) }
            return known
        }
        let name = name.prefix(1).uppercased() + name.dropFirst()
        projects.append(name)
        return name
    }

    func rename(_ old: String, to new: String) {
        guard !new.isEmpty, !(projects + archived + [noProject]).contains(new), let index = projects.firstIndex(of: old)
        else { return }
        projects[index] = new
        for index in tasks.indices where tasks[index].project == old { tasks[index].project = new }
        if collapsed.remove(old) != nil { collapsed.insert(new) }
        if filter == old { filter = new }
    }
    func archive(_ project: String) {
        projects.removeAll { $0 == project }
        archived.append(project)
    }
    func unarchive(_ project: String) {
        archived.removeAll { $0 == project }
        projects.append(project)
    }

    func closeQuick() {
        quickOpen = false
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
func hour(_ date: Date) -> Double {
    let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
    return Double(parts.hour!) + Double(parts.minute!) / 60
}
func dayName(_ date: Date, now: Date) -> String {
    let days = Calendar.current.dateComponents([.day], from: Calendar.current.startOfDay(for: date), to: now).day ?? 0
    return days == 0 ? "Today" : days == 1 ? "Yesterday" : "\(days) days ago"
}
