import Foundation
import Observation

/// Holds the Quick Track dialog: whether it shows, the search text, the search result and the highlighted row. It
/// starts and stops tracking from the dialog.
///
/// The dialog reads `content`, which reads the stores through `QuickTrackSources`, so its durations keep ticking. Each
/// search runs through the client, which ranks tasks with the application's search rule. A result for an older
/// query is dropped. While the dialog shows, the store searches again when the tasks change or the text means another
/// project.
@Observable
public final class QuickTrackStore: ChangeGuardedStore {
    public private(set) var isPresented = false
    public private(set) var query = ""
    private(set) var results: [String] = []
    /// The latest result without a search text, in rank order.
    @ObservationIgnored private var unfilteredResults: [String] = []
    /// The task list at the last search, so a changed list is searched once.
    @ObservationIgnored private var searchedTasks: [TaskItem] = []
    /// What the text meant at the last search, so changed projects are searched too.
    @ObservationIgnored private var searchedQuery = QuickTrackQuery()
    /// The row the user picked.
    private(set) var highlight: QuickTrackHighlight?
    /// The last task that a search left highlighted. Unless the user picked it, it loses the highlight when
    /// the running task turns out to have the typed name.
    private var foundTaskID: String?
    /// The step that picks when the chosen task started, or `nil` while the task list shows.
    private(set) var sinceStep: QuickTrackSinceStep?
    /// How far apart the since step's suggested times are. Settings changes it.
    public private(set) var switchTimeInterval: SwitchTimeInterval
    /// The core's last switch times and the request they answer, so a redraw in the same second doesn't cross the
    /// bridge again.
    @ObservationIgnored private var switchTimes: (request: SwitchTimesRequest, answer: Result<SwitchTimes, any Error>)?
    /// The first suggestion the core preselected for the open since step. It stands in for an untouched choice, so a
    /// refresh that preselects another one doesn't move it, also when the step opened before any suggestion existed.
    @ObservationIgnored private var pinnedSince: Date?
    private(set) var searchError: String?
    private(set) var createError: String?
    /// Whether a create request from the "Create and start" row is running.
    public private(set) var isCreating = false
    /// Whether a search for the current query is still running.
    public private(set) var isSearching = false
    private let searches = LatestRequest()
    private let taskEnds = LatestRequest()
    /// Counts the openings, so a create request that ends after the dialog closed doesn't touch a later opening.
    @ObservationIgnored private var session = 0
    /// Return or Tab pressed while a search ran. It runs once the result arrives, so it acts on the current query's
    /// match.
    @ObservationIgnored private var afterSearch: KeyAfterSearch?
    /// Reports to `TrackerSync` whether the dialog shows. `TrackerFeatures` sets it.
    // owned-state-exception: a command that `TrackerFeatures` points at `TrackerSync` once, which needs this store.
    @ObservationIgnored var setVisible: @MainActor (Bool) -> Void = { _ in }
    /// Called when Return can't act on the highlighted row, so the app can beep.
    // owned-state-exception: the app sets the beep once; the store holds no state through it.
    @ObservationIgnored public var onReject: @MainActor () -> Void = {}
    private let client: any TrackerClient
    private let rules: any WorklogRules
    private let clock: any TrackerClock
    private let calendar: Calendar
    private let sources: QuickTrackSources
    private let taskCopying: TaskCopying
    private let switchTimeIntervalRepository: (any SwitchTimeIntervalRepository)?
    private let tracking: TrackingStore
    private let projects: ProjectStore
    private let groups: TaskGroupStore
    private let reloadAfterWrite: @MainActor (_ then: () -> Void) async -> Void

    init(
        client: any TrackerClient, rules: any WorklogRules, clock: any TrackerClock, calendar: Calendar,
        sources: QuickTrackSources,
        taskCopying: TaskCopying, tracking: TrackingStore, projects: ProjectStore,
        groups: TaskGroupStore,
        switchTimeIntervalRepository: (any SwitchTimeIntervalRepository)? = nil,
        reloadAfterWrite: @escaping @MainActor (_ then: () -> Void) async -> Void
    ) {
        self.client = client
        self.rules = rules
        self.clock = clock
        self.calendar = calendar
        self.sources = sources
        self.taskCopying = taskCopying
        self.projects = projects
        self.groups = groups
        self.switchTimeIntervalRepository = switchTimeIntervalRepository
        switchTimeInterval = switchTimeIntervalRepository?.load() ?? .standard
        self.tracking = tracking
        self.reloadAfterWrite = reloadAfterWrite
        // The loop ends at the first change after the store is released.
        Task { [weak self, catalog = sources.catalog] in
            for await _ in Observations({ (catalog.tasks, projects.projects) }) {
                guard let self else { return }
                searchChangedTasks()
            }
        }
    }

    public var content: QuickTrackContent {
        let inputs = sources.read()
        let now = clock.now
        var step = shownSinceStep
        if step?.selected == nil { step?.selected = pinnedSince }
        let since = QuickTrackSinceContent(
            step, inputs: inputs, times: step.flatMap { askSwitchTimes($0, inputs: inputs, at: now) },
            now: now, calendar: calendar)
        if let step, step.selected == nil, step.typedTime == nil, let chosen = since?.chosen { pinnedSince = chosen }
        return QuickTrackContent(
            inputs, query: typed, results: results, highlight: highlight, foundTaskID: foundTaskID,
            messages: [searchError, createError].compactMap { $0 }, searchFailed: searchError != nil,
            isCreating: isCreating, since: since)
    }

    /// The search text as a task name and a project. Only the projects that take tasks can be picked.
    private var typed: QuickTrackQuery {
        QuickTrackQuery.read(query, projects: groups.projectsByLatestStart().filter(\.takesTasks), rules: rules)
    }

    /// The core's switch times for `step` at `now`, or `nil` while nothing runs or the step's task is gone (ADR 0057).
    /// The store asks again only when the request changes, which happens at most once a second.
    private func askSwitchTimes(
        _ step: QuickTrackSinceStep, inputs: QuickTrackInputs, at now: Date
    ) -> Result<SwitchTimes, any Error>? {
        guard let active = inputs.active, let task = inputs.tasks.first(where: { $0.id == step.taskID })
        else { return nil }
        let request = SwitchTimesRequest(
            runningStart: active.start, runningTaskName: inputs.runningTaskName, taskName: task.name,
            taskEnd: step.taskEnd,
            now: formatTimestamp(Date(timeIntervalSince1970: now.timeIntervalSince1970.rounded(.down))),
            timeZone: calendar.timeZone.identifier, intervalMinutes: switchTimeInterval.rawValue,
            typed: step.typedTime)
        if let switchTimes, switchTimes.request == request { return switchTimes.answer }
        let answer = Result { try SwitchTimes.ask(request, rules: rules) }
        switchTimes = (request, answer)
        return answer
    }

    /// Changes how far apart the suggested switch times are and saves the choice.
    public func setSwitchTimeInterval(_ interval: SwitchTimeInterval) {
        guard switchTimeInterval != interval else { return }
        switchTimeInterval = interval
        switchTimeIntervalRepository?.save(interval)
    }

    /// The since step while it can show: the worklog that ran when it opened still runs and the step's task is listed.
    /// When tracking stops or switches elsewhere, for example after a poll, or the task leaves the list, the dialog
    /// shows the task list again.
    private var shownSinceStep: QuickTrackSinceStep? {
        guard let step = sinceStep, tracking.active?.id == step.runningWorklogID,
            sources.catalog.tasks.contains(where: { $0.id == step.taskID })
        else { return nil }
        return step
    }

    /// The shown since step for an action. Drops a step that can no longer show, so the action applies to the task
    /// list and the step doesn't come back later.
    private func liveSinceStep() -> QuickTrackSinceStep? {
        if sinceStep != nil && shownSinceStep == nil { set(\.sinceStep, nil) }
        return sinceStep
    }

    /// The search field's text: the query, or the typed time in the since step.
    public var fieldText: String { shownSinceStep?.typed ?? query }

    /// Changes the search field's text: the query, or the typed time in the since step.
    public func setFieldText(_ value: String) {
        guard var step = liveSinceStep() else { return setQuery(value) }
        guard isPresented, value != step.typed else { return }
        step.typed = value
        step.switchesAfterRead = false
        set(\.sinceStep, step)
    }

    /// Tab, or the highlighted row's "Started earlier" button: opens the step that picks when the task `taskID`, or
    /// the highlighted task, started. Returns `false` while nothing runs, when the row isn't a task that can start, or
    /// when the step already shows. While a search for a typed query runs, Tab waits for its result and returns
    /// `true`, because the highlighted row may belong to the previous query. A clicked row is on screen, so it doesn't
    /// wait, and it drops a waiting Tab.
    @discardableResult
    public func beginSince(taskID: String? = nil) -> Bool {
        guard isPresented, liveSinceStep() == nil, !isCreating else { return false }
        if taskID != nil {
            afterSearch = nil
        } else if isSearching && !typed.isBlank {
            afterSearch = .beginSince
            return true
        }
        let content = content
        let highlighted: String? = if case .task(let id) = content.highlight { id } else { nil }
        guard content.canPickStart, let running = tracking.active, let taskID = taskID ?? highlighted,
            content.tasks.first(where: { $0.id == taskID })?.canStart == true
        else { return false }
        set(\.highlight, .task(taskID))
        pinnedSince = nil
        set(\.sinceStep, QuickTrackSinceStep(taskID: taskID, runningWorklogID: running.id))
        readTaskEnd(taskID)
        return true
    }

    /// Reads the end of the task's latest worklog for the since step, so the step offers no time that overlaps it. The
    /// history starts with the newest worklog, and worklogs of one task don't overlap, so its end is the latest one.
    private func readTaskEnd(_ taskID: String) {
        taskEnds.start({ [client] in try await client.history(taskID: taskID, cursor: nil) }) { [weak self] outcome in
            self?.finishTaskEnd(try? outcome.get().worklogs.first?.end)
        }
    }

    private func finishTaskEnd(_ end: String?) {
        // Without a step, the user went back to the list and the reply is dropped.
        guard var step = sinceStep else { return }
        step.isReadingTaskEnd = false
        step.taskEnd = end
        set(\.sinceStep, step)
        // A chosen time that the core no longer suggests gives way to its new preselection. Return didn't mean that one.
        if end != nil, let since = content.since, let chosen = step.selected ?? pinnedSince,
            !since.options.contains(where: { $0.date == chosen })
        {
            step.selected = nil
            pinnedSince = nil
            set(\.sinceStep, step)
            if step.switchesAfterRead && step.typedTime == nil { return onReject() }
        }
        if step.switchesAfterRead { activate() }
    }

    /// Moves the highlighted suggestion to an earlier (`earlier`) or later time. Returns `false` while a typed time
    /// replaces the suggestions, so the arrow key moves the text cursor.
    @discardableResult
    public func moveSince(earlier: Bool) -> Bool {
        guard var step = liveSinceStep(), step.typedTime == nil, let since = content.since else { return false }
        // The chosen time may be older than every suggestion, once newer ones pushed it out.
        guard let chosen = since.chosen,
            let next = earlier
                ? since.options.last(where: { $0.date < chosen }) : since.options.first(where: { $0.date > chosen })
        else { return true }
        step.selected = next.date
        step.switchesAfterRead = false
        set(\.sinceStep, step)
        return true
    }

    /// Picks the suggestion at `date`, for example when the pointer clicks it, and switches at that time. The click
    /// comes from an earlier render; a suggestion that has moved out of the step since is rejected.
    public func chooseSince(_ date: Date) {
        guard var step = liveSinceStep() else { return }
        guard content.since?.options.contains(where: { $0.date == date }) == true else { return onReject() }
        step.selected = date
        step.typed = ""
        set(\.sinceStep, step)
        activate()
    }

    /// Shows the dialog with an empty search and nothing highlighted.
    public func open() {
        guard !isPresented else { return }
        set(\.query, "")
        set(\.highlight, nil)
        set(\.sinceStep, nil)
        set(\.searchError, nil)
        set(\.createError, nil)
        afterSearch = nil
        session += 1
        isPresented = true
        setVisible(true)
        search()
    }

    public func close() {
        guard isPresented else { return }
        isPresented = false
        afterSearch = nil
        searches.reset()
        taskEnds.reset()
        set(\.isSearching, false)
        setVisible(false)
    }

    /// Changes the search text. `QuickTrackContent` highlights a match once the result arrives.
    public func setQuery(_ value: String) {
        guard isPresented, value != query else { return }
        query = value
        set(\.highlight, nil)
        set(\.foundTaskID, nil)
        set(\.createError, nil)
        afterSearch = nil
        search()
    }

    /// Esc clears the search text, or closes the dialog when the text is empty.
    public func cancel() {
        if liveSinceStep() != nil { return set(\.sinceStep, nil) }
        if query.isEmpty { close() } else { setQuery("") }
    }

    public func moveHighlight(down: Bool) {
        guard isPresented, liveSinceStep() == nil else { return }
        set(\.highlight, content.movingHighlight(down: down))
    }

    /// Highlights a row, for example when the pointer clicks it.
    public func highlight(_ row: QuickTrackHighlight) {
        guard isPresented else { return }
        set(\.highlight, row)
    }

    /// Runs Return: starts the highlighted task or stops the running one. The dialog closes once the tracker accepted
    /// the request, so a failure shows in it. Calls `onReject` when the highlighted row can't act right now. While a
    /// search for a typed query runs, Return waits for its result, so it acts on the current query's first match. In
    /// the since step it waits for the read of the task's latest worklog, so it doesn't switch at a time that overlaps.
    public func activate() {
        guard isPresented else { return }
        if sinceStep != nil && shownSinceStep == nil {
            // Tracking stopped or the task left the list while the step showed; the user meant a backdated switch.
            set(\.sinceStep, nil)
            return onReject()
        }
        if let step = sinceStep { return switchSince(step) }
        if isSearching && !typed.isBlank {
            afterSearch = .activate
            return
        }
        runHighlightedRow()
    }

    /// Runs a clicked row right away. The row is on screen, so a running search doesn't change what it does.
    public func activate(_ row: QuickTrackHighlight) {
        guard isPresented else { return }
        afterSearch = nil
        // The click comes from an earlier render; a row a newer search or reload removed isn't run.
        guard content.hasRow(row) else { return onReject() }
        set(\.highlight, row)
        runHighlightedRow()
    }

    /// Starts the since step's task at the chosen time, which stops the running worklog there.
    private func switchSince(_ step: QuickTrackSinceStep) {
        // `startTracking` ignores a task that can't start; checking here lets Return beep.
        guard let since = content.since, let chosen = since.chosen,
            sources.availability.canStart(taskID: step.taskID)
        else { return onReject() }
        if step.isReadingTaskEnd {
            var waiting = step
            waiting.switchesAfterRead = true
            return set(\.sinceStep, waiting)
        }
        tracking.startTracking(taskID: step.taskID, at: chosen, accepted: closeThisOpening())
    }

    /// Closes the dialog unless the user closed it and opened it again in the meantime.
    private func closeThisOpening() -> @MainActor () -> Void {
        { [weak self, session] in
            if session == self?.session { self?.close() }
        }
    }

    private func runHighlightedRow() {
        let content = content
        guard !isCreating, !tracking.isSubmitting else { return onReject() }
        if content.highlight == .create {
            guard content.canCreate, let name = content.createName else { return onReject() }
            create(name, in: content.createProject)
        } else if !performHighlightedAction(content) {
            onReject()
        }
    }

    /// Creates a task named `name` in `project`, reloads the task list and starts the new task, then closes the
    /// dialog. A rejected name, or a new task that doesn't start, keeps the dialog open with the error and the search
    /// text. A new project is saved first and stays when the task fails, so the same text then finds it.
    private func create(_ name: String, in project: QuickTrackProject) {
        if let message = TaskNameEditingPolicy.transportError(name) {
            set(\.createError, message)
            return onReject()
        }
        set(\.isCreating, true)
        set(\.createError, nil)
        let occurredAt = formatTimestamp(clock.now)
        Task { [weak self, session] in
            guard let self else { return }
            var createdProject: ProjectItem?
            do {
                var projectID: String?
                switch project {
                case .noProject: break
                case .existing(let existing): projectID = existing.id
                case .new(let projectName):
                    createdProject = try await projects.create(name: projectName, occurredAt: occurredAt)
                    projectID = createdProject?.id
                }
                let created = try await client.createTask(
                    name: name, projectID: projectID, occurredAt: occurredAt
                ).task
                groups.expand(projectID: created.projectId)
                await reloadAfterWrite({})
                startCreated(created, in: session)
            } catch {
                showCreateError(
                    ProjectStore.message(for: error, createdProject: createdProject, unsaved: "the task wasn't"),
                    in: session)
                await reloadAfterWrite({})
                // An uncertain failure may still have created the task; searching again lists it if it exists.
                if isPresented && session == self.session { search() }
                // Return stays blocked until the search runs, so it can't create the same task twice.
                set(\.isCreating, false)
            }
        }
    }

    /// Starts the new task and closes the dialog once the tracker accepted the start.
    private func startCreated(_ created: TaskItem, in session: Int) {
        guard sources.availability.canStart(taskID: created.id) else {
            return showFailedStart(of: created, in: session)
        }
        let closeAfterStart: @MainActor () -> Void = { [weak self] in
            guard let self else { return }
            set(\.isCreating, false)
            if session == self.session { close() }
        }
        tracking.startTracking(
            taskID: created.id,
            then: { [weak self] in
                guard let self, isCreating else { return }
                // A start whose reply got lost may still have worked.
                if tracking.active?.taskId == created.id {
                    closeAfterStart()
                } else {
                    showFailedStart(of: created, in: session)
                }
            }, accepted: closeAfterStart)
    }

    /// Ends a create whose new task didn't start: searches again, because the last search ran before the task
    /// existed, and shows the error. A successful start closes the dialog without searching, so the new task never
    /// shows as a highlighted row before the dialog closes.
    private func showFailedStart(of created: TaskItem, in session: Int) {
        set(\.isCreating, false)
        if isPresented && session == self.session { search() }
        showCreateError("Created \(created.name), but tracking couldn't start.", in: session)
    }

    /// Shows a create error only in the opening that sent the request.
    private func showCreateError(_ message: String, in session: Int) {
        guard isPresented, session == self.session else { return }
        set(\.createError, message)
    }

    /// The value a copy action copies for `taskID`, or for the highlighted row when `taskID` is `nil`. The header
    /// copies the running task. Returns `nil` when there's nothing to copy, such as a duration of a task without time
    /// today.
    public func copyValue(_ action: TaskCopyAction, taskID: String? = nil) -> String? {
        guard isPresented, let id = taskID ?? highlightedTaskID else { return nil }
        return taskCopying.value(action, taskID: id)
    }

    private var highlightedTaskID: String? {
        switch content.highlight {
        case .task(let id): return id
        case .header: return tracking.active?.taskId
        case .create, nil: return nil
        }
    }

    private func performHighlightedAction(_ content: QuickTrackContent) -> Bool {
        switch content.highlight {
        case .header:
            guard content.header.canStop, let worklogID = tracking.active?.id else { return false }
            tracking.stopTracking(worklogID: worklogID, accepted: closeThisOpening())
        case .task(let taskID):
            guard content.tasks.first(where: { $0.id == taskID })?.canStart == true else { return false }
            tracking.startTracking(taskID: taskID, accepted: closeThisOpening())
        case .create, nil:
            return false
        }
        return true
    }

    /// Searches again after the task list changed or the text means another project now, for example because another
    /// client created a task or renamed a project. A running create request searches on its own once it fails, and
    /// closes the dialog otherwise.
    private func searchChangedTasks() {
        guard isPresented, !isCreating, sources.catalog.tasks != searchedTasks || typed != searchedQuery else { return }
        search()
    }

    /// Searches for the current query. `close` and the next search drop the reply. The reply can take a while, for
    /// example behind a start that still runs. Without a search text, the list shows all tasks right away, and not the
    /// matches of the previous search: in the latest known order, followed by the tasks that result didn't have.
    /// A project that doesn't exist yet has no tasks to search.
    private func search() {
        let typed = typed
        searchedTasks = sources.catalog.tasks
        searchedQuery = typed
        guard let project = typed.searchedProject else {
            searches.reset()
            return finishSearch(.success([]))
        }
        set(\.isSearching, true)
        if typed.isBlank {
            let known = Set(unfilteredResults)
            set(\.results, unfilteredResults + sources.catalog.tasks.map(\.id).filter { !known.contains($0) })
        }
        searches.start({ [client] in
            try await client.searchTasks(query: typed.taskName, project: project)
        }) { [weak self] outcome in
            self?.finishSearch(outcome)
        }
    }

    /// Lists the found tasks. Stores the highlighted task, by default the first match, so it stays when a changed task list
    /// puts another task ahead of it, and Return starts the task that the user saw highlighted.
    private func accept(_ found: [String]) {
        set(\.results, found)
        if typed.isBlank { unfilteredResults = found }
        guard case .task(let id) = content.highlight else { return }
        set(\.foundTaskID, id)
        // Another task replaced the picked row, which must not take the highlight back when it returns.
        if highlight != .task(id) { set(\.highlight, nil) }
    }

    private func finishSearch(_ outcome: Result<[String], any Error>) {
        let error: String?
        switch outcome {
        case .success(let found):
            accept(found)
            error = nil
        case .failure(let failure):
            set(\.results, [])
            error = "Search failed: \(failure.localizedDescription)"
        }
        set(\.searchError, error)
        set(\.isSearching, false)
        let pending = afterSearch
        afterSearch = nil
        // A failed search leaves only the create row. A pending Return must not create a task from it, even if the user
        // chose that row.
        guard error == nil else { return }
        switch pending {
        case .activate: activate()
        case .beginSince: if !beginSince() { onReject() }
        case nil: break
        }
    }
}

/// A key that waits for the running search's result.
private enum KeyAfterSearch {
    case activate
    case beginSince
}
