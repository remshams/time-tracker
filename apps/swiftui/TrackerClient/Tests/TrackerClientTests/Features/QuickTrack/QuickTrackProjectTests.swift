import XCTest
@testable import TrackerClient

/// Projects in the Quick Track dialog. The Rust core's tests cover how it reads a text, so these answer for it.
@MainActor
final class QuickTrackProjectTests: XCTestCase {
    private let acme = ProjectItem(id: "acme", name: "Acme", archived: false)
    private let globex = ProjectItem(id: "globex", name: "Globex", archived: false)
    private let initech = ProjectItem(id: "initech", name: "Initech", archived: false)
    private lazy var review = task("review", "Code review", in: globex, day: 1)
    private lazy var acmeReview = task("acme-review", "Code review", in: acme, day: 2)
    private lazy var loose = task("loose", "Loose", in: nil, day: 9)
    private lazy var mail = task("mail", "Mail", in: globex, day: 3)

    private func task(_ id: String, _ name: String, in project: ProjectItem?, day: Int) -> TaskItem {
        TaskItem(
            id: id, name: name, archived: false, latestStart: "2024-12-0\(day)T08:00:00.000Z", projectId: project?.id)
    }

    /// What the core answers for the text after the #.
    private var matches: [String: [String?]] = ["": ["globex", "acme", nil], "glo": ["globex", nil], "Initech": []]

    /// Opens the dialog with `tasks` and answers the empty search in the given order.
    private func opened(
        _ tasks: [TaskItem], active: WorklogItem? = nil, projects: [ProjectItem]? = nil, defaultProject: String? = nil
    ) async throws -> (Fixture, QuickTrackStore) {
        let fixture = Fixture(defaultProject: MemoryDefaultProject(defaultProject))
        fixture.rules.taskQueryAnswer = { [unowned self] request in
            let parts = request.text.split(separator: "#", omittingEmptySubsequences: false).map(String.init)
            return TaskQueryAnswer(
                taskName: TaskNameEditingPolicy.normalized(parts[0]),
                project: .init(
                    text: parts[1],
                    matches: (matches[parts[1]] ?? [request.projects[0].id]).map {
                        .init(project: $0, text: "picks \($0 ?? "none")")
                    }))
        }
        fixture.sync.setWindowVisible(true)
        try await fixture.start(TaskListResources(tasks: tasks, projects: projects ?? [acme, globex], active: active))
        let store = fixture.features.quickTrack
        store.open()
        try await answer(fixture, .search(query: ""), with: tasks.map(\.id))
        return (fixture, store)
    }

    private func answer(_ fixture: Fixture, _ operation: FakeClient.Operation, with found: [String]) async throws {
        let search = try await fixture.client.next()
        XCTAssertEqual(search.operation, operation)
        try await fixture.update("the search result") {
            search.found(found)
        } until: {
            !fixture.features.quickTrack.isSearching
        }
    }

    private func headings(_ store: QuickTrackStore) -> [String] {
        store.content.tasks.map { ($0.heading.map { "\($0): " } ?? "") + $0.id }
    }

    func testWithoutATaskNameTheTasksStandBelowTheirProjectsWithTheLastTrackedFirst() async throws {
        let (fixture, store) = try await opened([loose, acmeReview, review, mail])
        defer { fixture.cleanup() }
        XCTAssertEqual(headings(store), ["Globex: review", "mail", "Acme: acme-review", "No project: loose"])
        XCTAssertTrue(store.content.isGrouped)
        XCTAssertNil(store.content.highlight)
        store.moveHighlight(down: true)
        store.moveHighlight(down: true)
        store.moveHighlight(down: true)
        XCTAssertEqual(store.content.highlight, .task("acme-review"), "The arrows follow the shown order.")

        store.setQuery("#")
        try await answer(fixture, .search(query: ""), with: [loose.id, review.id])
        XCTAssertEqual(headings(store), ["Globex: review", "No project: loose"])
        XCTAssertEqual(
            store.content.project,
            QuickTrackProjectChoice(
                picked: nil,
                others: [
                    .init(project: .existing(globex), text: "picks globex"),
                    .init(project: .existing(acme), text: "picks acme"),
                    .init(project: .noProject, text: "picks none"),
                ]))
        XCTAssertNil(store.content.highlight, "A # alone doesn't limit the list yet.")
    }

    func testATypedNameShowsTheProjectBesideEachTask() async throws {
        let active = WorklogItem(id: "running", taskId: mail.id, start: activeWorklog.start, end: nil)
        let (fixture, store) = try await opened([review, acmeReview, loose, mail], active: active)
        defer { fixture.cleanup() }
        store.setQuery("o")
        try await answer(fixture, .search(query: "o"), with: [acmeReview.id, loose.id, review.id])
        XCTAssertEqual(store.content.tasks.map(\.projectName), ["Acme", "No project", "Globex"])
        XCTAssertEqual(store.content.tasks.compactMap(\.heading), [])
        XCTAssertEqual(store.content.header.projectName, "Globex")
        XCTAssertEqual(store.content.createProjectText, "No project")
        XCTAssertNil(store.content.project)
    }

    func testWithoutAnyProjectNothingMentionsProjects() async throws {
        let (fixture, store) = try await opened([loose], projects: [])
        defer { fixture.cleanup() }
        XCTAssertFalse(store.content.hasProjects)
        XCTAssertFalse(store.content.isGrouped)
        XCTAssertEqual(headings(store), ["loose"])
        XCTAssertNil(store.content.tasks.first?.projectName)
        XCTAssertNil(store.content.createProjectText)
        XCTAssertNil(store.content.header.projectName)
    }

    func testAPickedProjectLimitsTheSearchAndTheNamesThatAreTaken() async throws {
        let (fixture, store) = try await opened([review, acmeReview, mail])
        defer { fixture.cleanup() }
        store.setQuery("#glo")
        XCTAssertEqual(
            store.content.project,
            QuickTrackProjectChoice(picked: .existing(globex), others: [.init(project: .noProject, text: "picks none")])
        )
        try await answer(
            fixture, .search(query: "", project: .project("globex")), with: [mail.id, review.id])
        XCTAssertEqual(
            store.content.highlight, .task("mail"), "The project limits the list, so its first task is chosen.")

        store.setQuery("mail #glo")
        try await answer(fixture, .search(query: "mail", project: .project("globex")), with: [mail.id])
        XCTAssertNil(store.content.createName, "Globex has this task.")

        store.setQuery("mail")
        try await answer(fixture, .search(query: "mail"), with: [mail.id])
        XCTAssertNil(store.content.createName, "Without a project, every task with the name counts.")
    }

    func testANameTakenInAnotherProjectCanBeCreatedInThePickedOne() async throws {
        let (fixture, store) = try await opened([mail, acmeReview])
        defer { fixture.cleanup() }
        store.setQuery("code review #glo")
        try await answer(fixture, .search(query: "code review", project: .project("globex")), with: [])
        XCTAssertEqual(store.content.createName, "code review")
        XCTAssertEqual(store.content.createProjectText, "Globex")
        XCTAssertEqual(store.content.highlight, .create)
        store.activate()
        let creation = try await fixture.client.next()
        XCTAssertEqual(
            creation.operation, .create(name: "code review", project: "globex", at: "2025-01-01T00:00:00.000Z"))
    }

    func testNoProjectSearchesOnlyTheTasksWithoutOne() async throws {
        let (fixture, store) = try await opened([loose, mail])
        defer { fixture.cleanup() }
        matches["none"] = [nil]
        store.setQuery("mail #none")
        try await answer(fixture, .search(query: "mail", project: .withoutProject), with: [])
        XCTAssertEqual(store.content.createName, "mail")
        XCTAssertEqual(store.content.createProject, .noProject)
        store.setQuery("#none")
        try await answer(fixture, .search(query: "", project: .withoutProject), with: [])
        XCTAssertEqual(store.content.emptyText, "No tasks to start without a project")
        store.setQuery("#glo")
        try await answer(fixture, .search(query: "", project: .project("globex")), with: [])
        XCTAssertEqual(store.content.emptyText, "No tasks to start in Globex")
    }

    func testReturnAloneCreatesNoProject() async throws {
        let (fixture, store) = try await opened([review])
        defer { fixture.cleanup() }
        var rejections = 0
        store.onReject = { rejections += 1 }
        store.setQuery("#Initech")
        XCTAssertFalse(store.isSearching, "A new project has no tasks to search.")
        XCTAssertEqual(store.content.tasks, [])
        XCTAssertNil(store.content.createName)
        XCTAssertEqual(store.content.emptyText, "Type a task name before the # to create both")
        store.setQuery("notes #Initech")
        XCTAssertEqual(store.content.createProjectText, "in new project “Initech”")
        XCTAssertNil(store.content.highlight)
        store.activate()
        XCTAssertEqual(rejections, 1)
        XCTAssertFalse(store.isCreating)
        store.moveHighlight(down: true)
        XCTAssertEqual(store.content.highlight, .create)
    }

    func testAFailedTaskKeepsTheNewProjectAndTheNextReturnCreatesOnlyTheTask() async throws {
        let (fixture, store) = try await opened([review])
        defer { fixture.cleanup() }
        store.setQuery("notes #Initech")
        store.moveHighlight(down: true)
        store.activate()
        let project = try await fixture.client.next()
        XCTAssertEqual(project.operation, .createProject(name: "Initech", at: "2025-01-01T00:00:00.000Z"))
        matches["Initech"] = ["initech"]
        project.saved(project: initech)
        let creation = try await fixture.client.next()
        XCTAssertEqual(creation.operation, .create(name: "notes", project: "initech", at: "2025-01-01T00:00:00.000Z"))
        creation.fail(BridgeFailure(message: "Rejected."))
        let reload = try await fixture.client.next()
        XCTAssertEqual(reload.operation, .refresh(.local))
        reload.succeed(TaskListResources(tasks: [review], projects: [acme, globex, initech], active: nil))
        try await answer(fixture, .search(query: "notes", project: .project("initech")), with: [])
        XCTAssertEqual(
            store.content.statusLines, ["The project \"Initech\" was created, but the task wasn't. Rejected."])
        XCTAssertEqual(store.content.highlight, .create)
        store.activate()
        let retry = try await fixture.client.next()
        XCTAssertEqual(retry.operation, .create(name: "notes", project: "initech", at: "2025-01-01T00:00:00.000Z"))
    }

    func testANewProjectDropsTheRunningSearch() async throws {
        let (fixture, store) = try await opened([review])
        defer { fixture.cleanup() }
        store.setQuery("code")
        let late = try await fixture.client.next()
        store.setQuery("code #Initech")
        XCTAssertFalse(store.isSearching)
        late.found([review.id])
        try await fixture.replyHandled()
        XCTAssertEqual(store.content.tasks, [])
    }

    func testAProjectChangedElsewhereIsSearchedInsteadOfTheOneBefore() async throws {
        let (fixture, store) = try await opened([review, acmeReview])
        defer { fixture.cleanup() }
        store.setQuery("code #glo")
        try await answer(fixture, .search(query: "code", project: .project("globex")), with: [review.id])
        matches["glo"] = ["acme"]
        fixture.features.projects.acceptTaskList(projects: [acme, globex, initech])
        try await answer(fixture, .search(query: "code", project: .project("acme")), with: [acmeReview.id])
        XCTAssertEqual(store.content.highlight, .task("acme-review"), "Return must not start Globex's task.")
    }

    func testReturnAndTabWaitForTheTasksOfATypedProject() async throws {
        let active = WorklogItem(id: "running", taskId: loose.id, start: activeWorklog.start, end: nil)
        let (fixture, store) = try await opened([loose, acmeReview, review], active: active)
        defer { fixture.cleanup() }
        store.setQuery("#glo")
        XCTAssertTrue(store.beginSince())
        XCTAssertNil(store.content.since, "The shown tasks may belong to the previous text.")
        try await answer(fixture, .search(query: "", project: .project("globex")), with: [review.id])
        XCTAssertEqual(store.content.highlight, .task("review"))
        let history = try await fixture.client.next()
        XCTAssertEqual(history.operation, .history(task: review.id, cursor: nil), "The step for the start opened.")
        store.cancel()
        matches["glob"] = ["globex"]
        store.setQuery("#glob")
        store.activate()
        let search = try await fixture.client.next()
        search.found([review.id])
        let start = try await fixture.client.next()
        XCTAssertEqual(start.operation, .start(task: "review", expected: "running", at: "2025-01-01T00:00:00.000Z"))
    }

    func testArchivedProjectsKeepTheirTasksButCannotBePicked() async throws {
        let archived = ProjectItem(id: "globex", name: "Globex", archived: true)
        let (fixture, store) = try await opened([review], projects: [acme, archived])
        defer { fixture.cleanup() }
        XCTAssertEqual(headings(store), ["Globex: review"])
        var offered: [String] = []
        fixture.rules.taskQueryAnswer = { request in
            offered = request.projects.map(\.name)
            return TaskQueryAnswer(taskName: "", project: nil)
        }
        store.setQuery("#x")
        XCTAssertEqual(offered, ["Acme"])
    }

    func testATextTheCoreCannotReadIsAllTaskName() async throws {
        let (fixture, store) = try await opened([review])
        defer { fixture.cleanup() }
        fixture.rules.taskQueryAnswer = nil
        store.setQuery(" fix #1 ")
        try await answer(fixture, .search(query: "fix #1"), with: [])
        XCTAssertEqual(store.content.createName, "fix #1")
    }

    func testANewTaskGoesToTheDefaultProjectWhileTheTextPicksNone() async throws {
        let (fixture, store) = try await opened([mail, acmeReview], defaultProject: acme.id)
        defer { fixture.cleanup() }
        fixture.features.taskGroups.show(only: ProjectFilter(projectID: globex.id))
        store.setQuery("mail")
        try await answer(fixture, .search(query: "mail"), with: [mail.id])
        XCTAssertNil(store.content.createName, "The default doesn't limit which tasks have the name already.")

        matches["none"] = [nil]
        for (text, search, project) in [
            ("notes #glo", SearchedProject.project(globex.id), "Globex"),
            ("notes #none", .withoutProject, "No project"),
            ("notes #", .any, "Acme"),
        ] {
            store.setQuery(text)
            try await answer(fixture, .search(query: "notes", project: search), with: [])
            XCTAssertEqual(store.content.createProjectText, project, text)
        }
        store.setQuery("notes")
        try await answer(fixture, .search(query: "notes"), with: [])
        XCTAssertEqual(store.content.createProjectText, "Acme")
        XCTAssertEqual(store.content.highlight, .create)
        store.activate()
        let creation = try await fixture.client.next()
        XCTAssertEqual(
            creation.operation, .create(name: "notes", project: acme.id, at: formatTimestamp(fixture.clock.now)))
    }

    func testAMissingOrArchivedDefaultProjectCreatesATaskWithoutOne() async throws {
        let archived = ProjectItem(id: acme.id, name: acme.name, archived: true)
        for projects in [[globex], [globex, archived]] {
            let (fixture, store) = try await opened([mail], projects: projects, defaultProject: acme.id)
            defer { fixture.cleanup() }
            store.setQuery("notes")
            try await answer(fixture, .search(query: "notes"), with: [])
            XCTAssertEqual(store.content.createProject, .noProject)
        }
    }
}
