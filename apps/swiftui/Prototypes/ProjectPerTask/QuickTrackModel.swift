import Foundation

/// One line in Quick Track.
struct QuickRow: Identifiable {
    let id: String
    /// Set while nothing is typed, when the list is grouped by project.
    var section: String?
    var taskID: String?
    var title: String
    var detail: String?
    var seconds = 0
    let run: () -> Void
}

extension Store {
    /// The text split at `#`. The project takes as many words after the `#` as a known project matches, and the rest
    /// belongs to the task, so `code #glo` and `#glo code` mean the same. Without a match it takes all of them as a new
    /// name. `#123` stays text.
    private var parsed: (words: String, project: String?) {
        let parts = query.split(separator: " ").map(String.init)
        guard let mark = parts.firstIndex(where: { $0.hasPrefix("#") && !($0.dropFirst().first?.isNumber ?? false) })
        else { return (parts.joined(separator: " "), nil) }
        let before = parts[..<mark]
        let after = [String(parts[mark].dropFirst())] + parts[(mark + 1)...]
        for count in stride(from: after.count, through: 1, by: -1) {
            let name = after[..<count].joined(separator: " ")
            if !matches(name).isEmpty { return ((before + after[count...]).joined(separator: " "), name) }
        }
        return (before.joined(separator: " "), after.joined(separator: " "))
    }
    /// Every typed word starts a word of the project's name. Loose matching would turn "#ace" into Acme.
    private func matches(_ name: String) -> [String] {
        let typed = name.lowercased().split(separator: " ")
        let found = (projects + [noProject]).filter { project in
            let words = project.lowercased().split(separator: " ")
            return typed.allSatisfy { part in words.contains { $0.hasPrefix(part) } }
        }
        // An exact name wins, then names that start with the text.
        let rank = { (project: String) in
            project.lowercased() == name.lowercased() ? 0 : project.lowercased().hasPrefix(name.lowercased()) ? 1 : 2
        }
        return (0...2).flatMap { step in found.filter { rank($0) == step } }
    }

    var taskWords: String { parsed.words }
    var isTypingProject: Bool { parsed.project != nil }
    /// The projects the `#` word can mean, best first. A bare `#` offers all of them.
    var candidates: [String] { parsed.project.map(matches) ?? [] }
    /// The project the `#` word stands for right now. Nothing has to be completed or confirmed.
    var typedProject: String? {
        guard let name = parsed.project, !name.isEmpty else { return nil }
        return candidates.first ?? name.prefix(1).uppercased() + name.dropFirst()
    }
    var typedProjectIsNew: Bool { typedProject.map { $0 != noProject && !projects.contains($0) } ?? false }

    var rows: [QuickRow] {
        let words = taskWords, typed = typedProject
        let idle = startable.filter { typed == nil || project($0) == typed }
        guard !words.isEmpty else {
            // Grouped by project, the project worked on last comes first.
            var order: [String] = []
            for task in idle where !order.contains(project(task)) { order.append(project(task)) }
            return order.flatMap { name in idle.filter { project($0) == name }.map { taskRow($0, section: name) } }
        }
        let detail = typedProjectIsNew ? "in new project \u{201C}\(typed!)\u{201D}" : typed ?? noProject
        return ranked(words, idle).map { taskRow($0) } + [
            QuickRow(id: "create", title: "Create and start \u{201C}\(words)\u{201D}", detail: detail) {
                self.start(self.addTask(words, project: typed.flatMap(self.addProject)))
            }
        ]
    }
    private func taskRow(_ task: PTask, section: String? = nil) -> QuickRow {
        QuickRow(
            id: task.id, section: section, taskID: task.id, title: task.name,
            detail: section == nil ? project(task) : nil, seconds: today(task.id)
        ) { self.start(task.id) }
    }

    /// Names that contain the text come first, then tasks found by a project's name ("code glo"), then names that only
    /// contain the letters. Otherwise "code" finds "CheckOut reDEsign" first.
    private func ranked(_ words: String, _ tasks: [PTask]) -> [PTask] {
        func rank(_ task: PTask) -> Int? {
            if task.name.localizedCaseInsensitiveContains(words) { return 0 }
            let parts = words.lowercased().split(separator: " ")
            let project = project(task).lowercased().split(separator: " ")
            let byWord = parts.allSatisfy { part in
                task.name.lowercased().contains(part) || project.contains { $0.hasPrefix(part) }
            }
            return byWord ? 1 : fuzzy(words, task.name) ? 2 : nil
        }
        return (0...2).flatMap { step in tasks.filter { rank($0) == step } }
    }
    private func fuzzy(_ needle: String, _ text: String) -> Bool {
        var rest = text.lowercased()[...]
        for character in needle.lowercased() where character != " " {
            guard let index = rest.firstIndex(of: character) else { return false }
            rest = rest[rest.index(after: index)...]
        }
        return true
    }

    /// Whether the text means the running task, which the header shows instead of the list.
    var namesRunningTask: Bool {
        guard let activeTask, !taskWords.isEmpty else { return false }
        return activeTask.name.localizedCaseInsensitiveContains(taskWords)
            && (typedProject == nil || typedProject == project(activeTask))
    }

    /// What Return does. Nothing is selected where Return could surprise.
    var defaultHighlight: String? {
        // A typo would otherwise create a project.
        if query.isEmpty || typedProjectIsNew { return nil }
        // The text names the running task, so don't start another one that only shares its letters, or create it twice.
        let first = rows.first?.taskID.map { task($0).name.localizedCaseInsensitiveContains(taskWords) } ?? false
        if namesRunningTask && !first { return nil }
        return rows.first?.id
    }

    // MARK: Keys

    func move(_ step: Int) {
        let ids = (active == nil ? [] : ["header"]) + rows.map(\.id)
        guard let highlight, let index = ids.firstIndex(of: highlight) else {
            // Up from nothing reaches the running task, as in the app.
            highlight = step < 0 && active != nil ? "header" : rows.first?.id
            return
        }
        self.highlight = ids[min(max(index + step, 0), ids.count - 1)]
    }
    func activate() {
        if highlight == "header" {
            stop()
            closeQuick()
        } else {
            rows.first { $0.id == highlight }?.run()
        }
    }
    func escape() { if query.isEmpty { closeQuick() } else { query = "" } }
}
