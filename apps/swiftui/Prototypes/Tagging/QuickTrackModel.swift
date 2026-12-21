import Foundation

extension Store {
    /// The words of the search text without its `#` words.
    var words: String { query.split(separator: " ").filter { !$0.hasPrefix("#") }.joined(separator: " ") }
    var typedTags: [String] {
        query.split(separator: " ").filter { $0.hasPrefix("#") }.map { $0.dropFirst().lowercased() }
    }

    /// E: the text split at `#`. The project takes as many words after the `#` as a known project matches, and the rest
    /// belongs to the task, so `code #glo` and `#glo code` mean the same. Without a match it takes all of them as a new
    /// name. `#123` stays text.
    private var parsed: (words: String, project: String?) {
        let parts = query.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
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
    private func matches(_ name: String) -> [String] {
        // Every typed word starts a word of the project's name. Loose matching would turn "#ace" into Acme.
        let typed = name.lowercased().split(separator: " ")
        let found = (projects + [noProject]).filter { project in
            let words = project.lowercased().split(separator: " ")
            return typed.allSatisfy { part in words.contains { $0.hasPrefix(part) } }
        }
        // An exact name wins, then names that start with the text.
        let rank = { (project: String) in
            project.lowercased() == name.lowercased() ? 0 : project.lowercased().hasPrefix(name.lowercased()) ? 1 : 2
        }
        return found.filter { rank($0) == 0 } + found.filter { rank($0) == 1 } + found.filter { rank($0) == 2 }
    }
    var taskWords: String { parsed.words }
    var isTypingProject: Bool { parsed.project != nil }
    /// E: the projects the `#` word can mean, best first. An empty `#` offers all of them.
    var candidates: [String] { parsed.project.map(matches) ?? [] }
    /// E: the project the `#` word stands for right now. Nothing has to be completed or confirmed.
    var typedProject: String? {
        guard let name = parsed.project, !name.isEmpty else { return nil }
        return candidates.first ?? name.prefix(1).uppercased() + name.dropFirst()
    }
    var typedProjectIsNew: Bool { typedProject.map { $0 != noProject && !projects.contains($0) } ?? false }

    var defaultHighlight: String? {
        if query.isEmpty && asking == nil { return nil }
        if option == .usual {
            // A typo would otherwise create a project, so Return alone never does.
            if typedProjectIsNew { return nil }
            // Only a project typed: it corrects the running time, and never starts a task nobody named.
            if taskWords.isEmpty { return retag == nil ? nil : "header" }
            // The text names the running task, so don't fall back to a task that only shares its letters.
            let named = { (id: String) in self.task(id).name.localizedCaseInsensitiveContains(self.taskWords) }
            if let active, named(active.taskID), !(rows.first?.taskID.map(named) ?? false) { return nil }
        }
        return rows.first?.id
    }

    var rows: [QuickRow] {
        switch option {
        case .project: projectRows
        case .hashtags: hashtagRows
        case .ask: asking.map(askRows) ?? askTaskRows
        case .current: currentRows
        case .usual: usualRows
        }
    }

    private func idle(_ needle: String) -> [PTask] {
        ranked(needle, recent.filter { $0.id != active?.taskID })
    }

    private func createRow(_ name: String, project: String?, tags: [String] = []) -> QuickRow {
        QuickRow(
            id: "create.\(project ?? "")", title: "Create and start \u{201C}\(name)\u{201D}",
            detail: tags.isEmpty ? project : tags.map { "#\($0)" }.joined(separator: " "), symbol: "plus.circle"
        ) { self.create(name, project: project.flatMap(self.addProject), tags: tags) }
    }

    // A: the list is grouped by project, and a project's name finds its tasks.
    private var projectRows: [QuickRow] {
        let names: [String?] = projects + [nil]
        let found = names.flatMap { project in
            recent.filter { task in
                task.id != active?.taskID && task.project == project
                    && query.split(separator: " ").allSatisfy {
                        fuzzy(String($0), task.name) || (project?.lowercased().hasPrefix($0.lowercased()) ?? false)
                    }
            }.map { task in
                QuickRow(
                    id: task.id, section: project ?? noProject, taskID: task.id, title: task.name, seconds: today(task.id)
                ) { self.start(task.id, project: project) }
            }
        }
        return query.isEmpty ? found : found + names.map { createRow(query, project: $0) }
    }

    // B: a # word narrows the list to tasks with that tag, and tags a new task.
    private var hashtagRows: [QuickRow] {
        let found = idle(words).filter { task in
            typedTags.allSatisfy { tag in task.tags.contains { $0.hasPrefix(tag) } }
        }.map { task in
            QuickRow(
                id: task.id, taskID: task.id, title: task.name,
                detail: task.tags.map { "#\($0)" }.joined(separator: " "), seconds: today(task.id)
            ) { self.start(task.id, project: nil) }
        }
        return words.isEmpty ? found : found + [createRow(words, project: nil, tags: typedTags)]
    }

    // C: Return on a task asks for the project, with the last one first.
    private var askTaskRows: [QuickRow] {
        let found = idle(query).map { task in
            QuickRow(id: task.id, taskID: task.id, title: task.name, seconds: today(task.id)) { self.ask(task.id) }
        }
        guard !query.isEmpty else { return found }
        return found + [
            QuickRow(id: "create", title: "Create \u{201C}\(query)\u{201D}", symbol: "plus.circle") {
                let id = "n\(self.tasks.count)"
                self.tasks.append(PTask(id: id, name: self.query))
                self.ask(id)
            }
        ]
    }
    private func ask(_ id: String) {
        asking = id
        query = ""
        highlight = defaultHighlight
    }
    private func askRows(_ id: String) -> [QuickRow] {
        let last = lastProject(id)
        let names: [String?] = [last] + (projects.map(Optional.some) + [nil]).filter { $0 != last }
        return names.filter { fuzzy(query, $0 ?? noProject) }.map { name in
            QuickRow(
                id: "project.\(name ?? "")", title: name ?? noProject, detail: name == last ? "Last used" : nil,
                symbol: name == nil ? "circle.dashed" : "folder"
            ) { self.start(id, project: name) }
        }
    }

    // D: every start goes to the current project.
    private var currentRows: [QuickRow] {
        let found = idle(query).map { task in
            QuickRow(id: task.id, taskID: task.id, title: task.name, seconds: today(task.id)) {
                self.start(task.id, project: self.current)
            }
        }
        return query.isEmpty ? found : found + [createRow(query, project: current)]
    }

    // E: each row shows the project its time will go to. A # word changes that for every row at once.
    private var usualRows: [QuickRow] {
        let words = taskWords, typed = typedProject
        // The running task is listed too when the typed project would start it for another one.
        let found = ranked(
            words, recent.filter { $0.id != active?.taskID || typed == nil || typed != active?.project ?? noProject })
        // With only a project typed, its own tasks come first.
        let browsing = typed != nil && words.isEmpty
        let ordered = browsing ? found.filter { $0.project == typed } + found.filter { $0.project != typed } : found
        let rows = ordered.flatMap { task in
            let usual = task.project ?? noProject
            guard let typed else {
                let running = task.id == active?.taskID
                let last = lastProject(task.id) ?? noProject
                return offeredProjects(task).filter { !running || $0 != active?.project ?? noProject }.map {
                    usualRow(task, $0, note: running ? "new time" : $0 == last && last != usual ? "last time" : nil)
                }
            }
            let section = browsing ? (usual == typed ? typed : "Other tasks, tracked for \(typed)") : nil
            return [usualRow(task, typed, note: task.id == active?.taskID ? "new time" : nil, section: section)]
        }
        guard !words.isEmpty else { return rows }
        let title = "Create and start \u{201C}\(words)\u{201D}"
        return rows + [
            QuickRow(id: "create", title: title, detail: label(typed ?? noProject), symbol: "plus.circle") {
                self.create(words, project: typed.flatMap(self.addProject))
            }
        ] + literalProjectRow(words)
    }
    /// "#north" means Northwind shop. This last row still allows a new project called North.
    private func literalProjectRow(_ words: String) -> [QuickRow] {
        guard let name = parsed.project, !name.isEmpty, !typedProjectIsNew, typedProject?.lowercased() != name.lowercased()
        else { return [] }
        let project = name.prefix(1).uppercased() + name.dropFirst()
        return [
            QuickRow(
                id: "create.literal", title: "Create and start \u{201C}\(words)\u{201D}",
                detail: "in new project \u{201C}\(project)\u{201D}", symbol: "folder.badge.plus"
            ) { self.create(words, project: self.addProject(project)) }
        ]
    }
    private func usualRow(_ task: PTask, _ project: String, note: String? = nil, section: String? = nil) -> QuickRow {
        QuickRow(
            id: "\(task.id)@\(project)", section: section, taskID: task.id, title: task.name,
            detail: label(project), note: note,
            differs: project != task.project ?? noProject, seconds: today(task.id, for: project)
        ) { self.startUsual(task.id, project: self.addProject(project)) }
    }
    private func label(_ project: String) -> String { typedProjectIsNew ? "in new project \u{201C}\(project)\u{201D}" : project }

    // MARK: Keys

    func move(_ step: Int) {
        let ids = (active == nil || asking != nil ? [] : ["header"]) + rows.map(\.id)
        // Up from nothing reaches the running task, as in the app.
        if highlight == nil, step < 0, ids.first == "header" { return highlight = "header" }
        guard !ids.isEmpty else { return }
        guard let highlight, let index = ids.firstIndex(of: highlight) else {
            self.highlight = rows.first?.id
            return
        }
        self.highlight = ids[min(max(index + step, 0), ids.count - 1)]
    }

    func activate() {
        if highlight == "header" {
            runHeader()
        } else {
            rows.first { $0.id == highlight }?.run()
        }
    }

    /// E: the header offers to correct the running time instead of stopping it, as long as the text can mean it.
    var retag: String? {
        guard option == .usual, let active, let typedProject, !typedProjectIsNew,
            typedProject != active.project ?? noProject,
            taskWords.isEmpty || task(active.taskID).name.localizedCaseInsensitiveContains(taskWords)
        else { return nil }
        return typedProject
    }

    func runHeader() {
        if let retag, let active {
            setProject(log: active.id, addProject(retag))
        } else {
            stop()
        }
        closeQuick()
    }

    func tab() {
        guard option == .current else { return }
        let names: [String?] = projects + [nil]
        current = names[((names.firstIndex(of: current) ?? 0) + 1) % names.count]
    }

    func escape() {
        if asking != nil {
            asking = nil
            highlight = nil
        } else if !query.isEmpty {
            query = ""
        } else {
            closeQuick()
        }
    }
}
