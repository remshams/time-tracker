import AppKit
import SwiftUI
import TrackerClient

// Renders the tracker window offscreen with fixture data and writes PNGs, so a design can be reviewed without
// launching the app or taking over the desktop. It replaces the Rust worker with an in-memory client.

private let fixtureNow = parseTimestamp("2026-11-13T15:42:10.000Z")!

private func stamp(_ offset: TimeInterval) -> String {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return formatter.string(from: fixtureNow.addingTimeInterval(offset))
}

private let hour: TimeInterval = 3600
private let day: TimeInterval = 86400

/// A fixture project's ID. The Rust core's totals per project need real project UUIDs.
private func projectID(_ number: Int) -> String {
    "00000000-0000-4000-9000-\(String(format: "%012d", number))"
}

private let fixtureTasks: [TaskItem] = [
    TaskItem(id: "t1", name: "Checkout redesign", archived: false, latestStart: stamp(-1.2 * hour), projectId: projectID(1)),
    TaskItem(id: "t2", name: "Code review", archived: false, latestStart: stamp(-3.5 * hour), projectId: projectID(2)),
    TaskItem(id: "t3", name: "Team sync and planning", archived: false, latestStart: stamp(-5 * hour)),
    TaskItem(
        id: "t4", name: "Invoice export for the quarterly finance report", archived: false,
        latestStart: stamp(-1 * day), projectId: projectID(1)),
    TaskItem(id: "t5", name: "Support inbox", archived: false, latestStart: stamp(-2 * day)),
    TaskItem(id: "t6", name: "Database migration", archived: false, latestStart: stamp(-6 * day)),
    TaskItem(id: "t7", name: "Hiring interviews", archived: false, latestStart: nil),
    TaskItem(id: "t8", name: "Old landing page", archived: true, latestStart: stamp(-40 * day), projectId: projectID(1)),
]

/// The fixture's tasks and a second "Code review", in Globex.
private let sameNameTasks =
    fixtureTasks + [
        TaskItem(
            id: "t9", name: "Code review", archived: false, latestStart: stamp(-4 * hour), projectId: projectID(3))
    ]

/// A running worklog of the task `id`.
private func running(_ id: String) -> WorklogItem {
    WorklogItem(id: worklogID(1), taskId: id, start: stamp(-1.2 * hour), end: nil)
}

private let fixtureProjects: [ProjectItem] = [
    ProjectItem(id: projectID(1), name: "Acme", archived: false),
    ProjectItem(id: projectID(2), name: "Northwind shop relaunch and customer data migration 2027", archived: false),
    ProjectItem(id: projectID(3), name: "Globex", archived: false),
]

/// A fixture worklog's ID. The Rust core's worklog days need real worklog UUIDs.
private func worklogID(_ number: Int) -> String {
    "00000000-0000-4000-8000-\(String(format: "%012d", number))"
}

private let fixtureActive = running("t1")

/// A worklog that started four minutes ago, right after another one.
private let fixtureSwitched = WorklogItem(id: worklogID(50), taskId: "t5", start: stamp(-4.0 / 60 * hour), end: nil)

private let fixtureHistory: [WorklogItem] = [
    fixtureActive,
    WorklogItem(id: worklogID(2), taskId: "t1", start: stamp(-4.1 * hour), end: stamp(-2.9 * hour)),
    WorklogItem(id: worklogID(3), taskId: "t1", start: stamp(-6.5 * hour), end: stamp(-5.25 * hour)),
    WorklogItem(id: worklogID(4), taskId: "t1", start: stamp(-1 * day - 2 * hour), end: stamp(-1 * day + 0.5 * hour)),
    WorklogItem(id: worklogID(5), taskId: "t1", start: stamp(-1 * day - 5 * hour), end: stamp(-1 * day - 3 * hour)),
    WorklogItem(id: worklogID(6), taskId: "t1", start: stamp(-2 * day - 1 * hour), end: stamp(-2 * day + 1.75 * hour)),
    WorklogItem(id: worklogID(7), taskId: "t1", start: stamp(-4 * day - 3 * hour), end: stamp(-4 * day - 2.5 * hour)),
    WorklogItem(id: worklogID(8), taskId: "t1", start: stamp(-5 * day - 6 * hour), end: stamp(-5 * day - 1 * hour)),
    // 22:42 to 01:42 UTC, for the dialogs' overnight span. Its scenario opens it in UTC, so it crosses midnight in
    // every host time zone.
    WorklogItem(id: worklogID(9), taskId: "t3", start: stamp(-1 * day + 7 * hour), end: stamp(-1 * day + 10 * hour)),
    // Ended 27 minutes ago, while the running worklog of another task ran.
    WorklogItem(id: worklogID(10), taskId: "t5", start: stamp(-2 * hour), end: stamp(-0.45 * hour)),
]

/// The fixture task `id`, as a sidebar row hands it to a dialog.
private func fixtureTask(_ id: String) -> TaskItem {
    fixtureTasks.first { $0.id == id }!
}

/// The history's fixture worklog `number`, as a history row hands it to a dialog.
private func fixtureWorklog(_ number: Int) -> WorklogItem {
    fixtureHistory.first { $0.id == worklogID(number) }!
}

private let fixtureTotals: [TaskReportTotal] = [
    TaskReportTotal(taskId: "t1", durationMicroseconds: Int64(3.6 * hour * 1_000_000)),
    TaskReportTotal(taskId: "t2", durationMicroseconds: Int64(0.75 * hour * 1_000_000)),
    TaskReportTotal(taskId: "t3", durationMicroseconds: Int64(1.5 * hour * 1_000_000)),
]

/// The fixture's local calendar, which the overview names its days and times in.
private let fixtureCalendar = Calendar(identifier: .gregorian)

/// One worklog's part on a fixture day, in local wall-clock hours.
private struct OverviewPart {
    let worklog: Int
    let taskID: String
    let start: Double
    let end: Double
    var continuesBefore = false
    var continuesAfter = false
    var running = false
}

/// A day of the overview as the Rust core sends it, built from `parts` in local hours on the day `daysAgo` days before
/// the fixture's today. The fixture is small, so it lists its parts in the order of their starts, and the last part
/// ends last.
private func overviewDay(daysAgo: Int, _ parts: [OverviewPart]) -> DayOverviewDay {
    let today = fixtureCalendar.startOfDay(for: fixtureNow)
    let midnight = fixtureCalendar.date(byAdding: .day, value: -daysAgo, to: today)!
    let local = fixtureCalendar.dateComponents([.year, .month, .day], from: midnight)
    let date = String(format: "%04d-%02d-%02d", local.year!, local.month!, local.day!)
    let at = { (hours: Double) in stamp(midnight.addingTimeInterval(hours * hour).timeIntervalSince(fixtureNow)) }
    let tasks = Dictionary(uniqueKeysWithValues: fixtureTasks.map { ($0.id, $0) })
    let segments = parts.map { part in
        let task = tasks[part.taskID]!
        return DayOverviewSegment(
            worklogId: worklogID(part.worklog), key: "\(worklogID(part.worklog))@\(date)", taskId: task.id,
            taskName: task.name, taskArchived: task.archived, projectId: task.projectId, start: at(part.start), end: at(part.end),
            worklogStart: at(part.start - (part.continuesBefore ? 1.5 : 0)), worklogEnd: part.running ? nil : at(part.end),
            startHour: part.start, endHour: part.end, seconds: Int(((part.end - part.start) * hour).rounded()),
            offsetSeconds: part.continuesBefore ? Int(1.5 * hour) : 0, continuesBefore: part.continuesBefore,
            continuesAfter: part.continuesAfter, running: part.running)
    }
    // A gap starts where every earlier part has ended, so overlapping parts don't open one.
    var gaps: [DayOverviewGap] = []
    var latestEnd = parts.first?.end ?? 0
    for part in parts.dropFirst() {
        if part.start - latestEnd >= 1.0 / 60 {
            gaps.append(
                DayOverviewGap(
                    start: at(latestEnd), end: at(part.start), startHour: latestEnd, endHour: part.start,
                    seconds: Int(((part.start - latestEnd) * hour).rounded())))
        }
        latestEnd = max(latestEnd, part.end)
    }
    var totals: [String: Int] = [:]
    for segment in segments { totals[segment.taskId, default: 0] += segment.seconds }
    let taskTotals = totals.map { id, seconds in
        DayOverviewTaskTotal(
            taskId: id, taskName: tasks[id]!.name, taskArchived: tasks[id]!.archived, projectId: tasks[id]!.projectId,
            seconds: seconds)
    }
    .sorted { $0.seconds != $1.seconds ? $0.seconds > $1.seconds : $0.taskName < $1.taskName }
    let projectTotals = Dictionary(grouping: taskTotals, by: \.projectId).map { id, totals in
        DayOverviewProjectTotal(projectId: id, seconds: totals.reduce(0) { $0 + $1.seconds })
    }
    .sorted { ($1.projectId == nil ? 1 : 0, $0.seconds) > ($0.projectId == nil ? 1 : 0, $1.seconds) }
    let total = segments.reduce(0) { $0 + $1.seconds }
    // Tracked time counts overlapping parts once, as the core's does.
    var trackedHours = 0.0
    var coveredUntil = -Double.infinity
    for part in parts {
        trackedHours += max(0, part.end - max(part.start, coveredUntil))
        coveredUntil = max(coveredUntil, part.end)
    }
    return DayOverviewDay(
        date: date, totalSeconds: total, trackedSeconds: Int((trackedHours * hour).rounded()), untrackedSeconds: gaps.reduce(0) { $0 + $1.seconds },
        firstStart: segments.first?.start, lastEnd: segments.last?.end,
        axis: DayOverviewAxis(
            startHour: min(8, Int((parts.first?.start ?? 8).rounded(.down))),
            endHour: max(18, Int((parts.last?.end ?? 18).rounded(.up)))),
        segments: segments, gaps: gaps, taskTotals: taskTotals, projectTotals: projectTotals)
}

/// The last 7 days at the fixture's time, oldest first. Today's last worklog runs, as `fixtureActive` does.
private let fixtureOverview = overview(
    endingWith: [OverviewPart(worklog: 1, taskID: "t1", start: fixtureNowHour - 1.2, end: fixtureNowHour, running: true)])

/// The same days, but today ends with two short worklogs, the last of which is `fixtureSwitched`.
private let fixtureSwitchedOverview = overview(endingWith: [
    OverviewPart(worklog: 1, taskID: "t1", start: fixtureNowHour - 1.2, end: fixtureNowHour - 0.25),
    OverviewPart(worklog: 51, taskID: "t2", start: fixtureNowHour - 0.25, end: fixtureNowHour - 4.0 / 60),
    OverviewPart(worklog: 50, taskID: "t5", start: fixtureNowHour - 4.0 / 60, end: fixtureNowHour, running: true),
])

private let fixtureNowHour = fixtureNow.timeIntervalSince(fixtureCalendar.startOfDay(for: fixtureNow)) / hour

private func overview(endingWith latest: [OverviewPart]) -> DayOverview {
    let now = fixtureNowHour
    let today = [
        OverviewPart(worklog: 10, taskID: "t3", start: now - 7.25, end: now - 6.5),
        OverviewPart(worklog: 3, taskID: "t1", start: now - 6.5, end: now - 5),
        OverviewPart(worklog: 11, taskID: "t3", start: now - 5, end: now - 4.25),
        OverviewPart(worklog: 12, taskID: "t2", start: now - 3.5, end: now - 2.75),
        OverviewPart(worklog: 2, taskID: "t1", start: now - 2.75, end: now - 1.85),
    ] + latest
    // Yesterday starts with the end of a worklog from the evening before and has a long untracked night.
    let yesterday = [
        OverviewPart(worklog: 20, taskID: "t4", start: 0, end: 0.75, continuesBefore: true),
        OverviewPart(worklog: 21, taskID: "t4", start: 8.75, end: 10.5),
        OverviewPart(worklog: 22, taskID: "t2", start: 10.5, end: 11.25),
        OverviewPart(worklog: 4, taskID: "t1", start: 13, end: 15.5),
        OverviewPart(worklog: 23, taskID: "t8", start: 15.75, end: 16.3),
        OverviewPart(worklog: 24, taskID: "t1", start: 16.3, end: 18.1),
    ]
    let days = [
        // Only late work, far below the axis's first hours.
        overviewDay(daysAgo: 6, [OverviewPart(worklog: 30, taskID: "t6", start: 22.5, end: 23.25)]),
        overviewDay(daysAgo: 5, []),
        // More hours than the window shows.
        overviewDay(daysAgo: 4, [
            OverviewPart(worklog: 31, taskID: "t1", start: 5, end: 9),
            OverviewPart(worklog: 32, taskID: "t3", start: 10, end: 13),
            OverviewPart(worklog: 42, taskID: "t2", start: 15, end: 17.5),
            OverviewPart(worklog: 43, taskID: "t6", start: 19.5, end: 21),
            OverviewPart(worklog: 44, taskID: "t1", start: 22.75, end: 23.5),
        ]),
        // A long worklog follows four quick switches and shares narrow lanes with them. Later, worklogs of different
        // tasks overlap in three lanes, a short worklog runs straight into the next one, and the last one reaches into the
        // folded evening.
        overviewDay(daysAgo: 3, [
            OverviewPart(worklog: 53, taskID: "t5", start: 8.5, end: 8.5 + 2.0 / 60),
            OverviewPart(worklog: 54, taskID: "t2", start: 8.5 + 2.0 / 60, end: 8.5 + 4.0 / 60),
            OverviewPart(worklog: 55, taskID: "t6", start: 8.5 + 4.0 / 60, end: 8.5 + 6.0 / 60),
            OverviewPart(worklog: 56, taskID: "t2", start: 8.5 + 6.0 / 60, end: 8.5 + 8.0 / 60),
            OverviewPart(worklog: 33, taskID: "t1", start: 8.5 + 8.0 / 60, end: 11),
            OverviewPart(worklog: 37, taskID: "t3", start: 9.5, end: 10.25),
            OverviewPart(worklog: 38, taskID: "t2", start: 12, end: 12.15),
            OverviewPart(worklog: 39, taskID: "t1", start: 12.15, end: 13.5),
            OverviewPart(worklog: 40, taskID: "t5", start: 14, end: 16.5),
            OverviewPart(worklog: 41, taskID: "t6", start: 14.5, end: 15.5),
            OverviewPart(worklog: 34, taskID: "t4", start: 15, end: 17.5),
            OverviewPart(worklog: 57, taskID: "t5", start: 18 - 1.0 / 60, end: 18),
        ]),
        // Gaps after worklogs that are drawn taller than their time, and an archived task among overlapping worklogs.
        overviewDay(daysAgo: 2, [
            OverviewPart(worklog: 35, taskID: "t6", start: 9, end: 9 + 1.0 / 60),
            OverviewPart(worklog: 45, taskID: "t6", start: 9.5, end: 11),
            OverviewPart(worklog: 46, taskID: "t2", start: 11, end: 11 + 5.0 / 60),
            OverviewPart(worklog: 47, taskID: "t2", start: 11.85, end: 12.35),
            OverviewPart(worklog: 48, taskID: "t1", start: 13, end: 13.85),
            OverviewPart(worklog: 49, taskID: "t8", start: 13.3, end: 14.5),
            OverviewPart(worklog: 52, taskID: "t3", start: 13.4, end: 15),
            OverviewPart(worklog: 36, taskID: "t4", start: 22.5, end: 24, continuesAfter: true),
        ]),
        overviewDay(daysAgo: 1, yesterday),
        overviewDay(daysAgo: 0, today),
    ]
    return DayOverview(days: days)
}

/// The fixture's tasks and 24 more with long names, in different projects.
private let manyLongTasks =
    fixtureTasks
    + (1...24).map { number in
        TaskItem(
            id: "long\(number)",
            name: "Prepare the data migration workshop with the customer's operations team, part \(number)",
            archived: false, latestStart: stamp(-Double(number + 6) * day),
            projectId: number % 4 == 0 ? nil : projectID(number % 3 + 1))
    }

private struct Scenario {
    let name: String
    let tasks: [TaskItem]
    let active: WorklogItem?
    let select: String?
    /// Selects these tasks together in the sidebar.
    var selectTogether: Set<String> = []
    /// Shows every icon button as hovered, for reviewing the hover circle.
    var showsHover = false
    /// Selects the day overview and steps back this many days.
    var overviewDaysAgo: Int? = nil
    var overview = fixtureOverview
    /// Selects this fixture worklog on the overview's day once the window shows, which opens its inspector and scrolls
    /// the timeline to it.
    var selectedWorklog: Int? = nil
    /// Opens a dialog once the window has loaded. The capture then shows the sheet over the window.
    var sheet: ((TrackerFeatures) -> Void)? = nil
    /// Also renders the sheet in the window that the native UI tests get on the CI runner, and fails the run when the
    /// sheet's bottom edge comes closer to that window's bottom edge than `sheetFitMargin`.
    var mustFitUITestWindow = false
    /// The projects the tracker has, or none for the plain list of tasks without a project.
    var projects = fixtureProjects
    /// Collapses the sidebar's groups with these titles.
    var collapsed: Set<String> = []
    /// Shows only this project's tasks in the sidebar.
    var filter: ProjectFilter? = nil
    /// The saved default project.
    var defaultProject: String? = nil
    /// Fails the history and day overview reads as an unreachable tracker would, so the panels show their error.
    var readsFail = false
}

private let scenarios: [Scenario] = [
    Scenario(name: "tracking", tasks: fixtureTasks, active: fixtureActive, select: "t1"),
    Scenario(name: "tracking-hover", tasks: fixtureTasks, active: fixtureActive, select: "t1", showsHover: true),
    Scenario(
        name: "projects-collapsed", tasks: fixtureTasks, active: fixtureActive, select: "t3",
        collapsed: ["Acme", "Northwind shop relaunch and customer data migration 2027"]),
    Scenario(
        name: "projects-filtered", tasks: fixtureTasks, active: fixtureActive, select: "t1",
        filter: ProjectFilter(projectID: fixtureProjects[0].id)),
    Scenario(
        name: "projects-none",
        tasks: tasksWithoutProjects,
        active: fixtureActive, select: "t1", projects: []),
    // The pill names the project below the task: two tasks with the same name, and no project.
    Scenario(name: "pill-same-name", tasks: sameNameTasks, active: running("t2"), select: "t2"),
    Scenario(name: "pill-same-name-other", tasks: sameNameTasks, active: running("t9"), select: "t9"),
    Scenario(name: "pill-no-project", tasks: sameNameTasks, active: running("t3"), select: "t3"),
    Scenario(name: "idle", tasks: fixtureTasks, active: nil, select: "t2"),
    Scenario(name: "empty", tasks: [], active: nil, select: nil),
    Scenario(name: "overview-today", tasks: fixtureTasks, active: fixtureActive, select: "t1", overviewDaysAgo: 0),
    Scenario(
        name: "overview-projects-none", tasks: fixtureTasks, active: fixtureActive, select: "t1", overviewDaysAgo: 0,
        projects: []),
    Scenario(
        name: "overview-past-day", tasks: fixtureTasks, active: fixtureActive, select: "t1", overviewDaysAgo: 1),
    Scenario(
        name: "overview-lanes", tasks: fixtureTasks, active: fixtureActive, select: "t1", overviewDaysAgo: 3),
    Scenario(
        name: "overview-empty-day", tasks: fixtureTasks, active: fixtureActive, select: "t1", overviewDaysAgo: 5),
    Scenario(
        name: "overview-switched", tasks: fixtureTasks, active: fixtureSwitched, select: "t1", overviewDaysAgo: 0,
        overview: fixtureSwitchedOverview),
    Scenario(
        name: "overview-short-worklogs", tasks: fixtureTasks, active: fixtureActive, select: "t1", overviewDaysAgo: 2),
    Scenario(
        name: "overview-late-day", tasks: fixtureTasks, active: fixtureActive, select: "t1", overviewDaysAgo: 6),
    Scenario(
        name: "overview-selection", tasks: fixtureTasks, active: fixtureActive, select: "t1", overviewDaysAgo: 4,
        selectedWorklog: 44),
    Scenario(name: "history-unavailable", tasks: fixtureTasks, active: fixtureActive, select: "t1", readsFail: true),
    Scenario(
        name: "overview-unavailable", tasks: fixtureTasks, active: fixtureActive, select: "t1",
        overviewDaysAgo: 0, readsFail: true),
    Scenario(
        name: "inspector", tasks: fixtureTasks, active: fixtureActive, select: "t1", overviewDaysAgo: 0,
        selectedWorklog: 2),
    Scenario(
        name: "inspector-running", tasks: fixtureTasks, active: fixtureActive, select: "t1",
        overviewDaysAgo: 0, selectedWorklog: 1),
    Scenario(
        name: "sheet-task-new", tasks: fixtureTasks, active: fixtureActive, select: "t1",
        sheet: { features in
            features.taskCreation.open()
            features.taskCreation.setName("Quarterly planning")
        }),
    Scenario(
        name: "sheet-task-new-long-project", tasks: fixtureTasks, active: fixtureActive, select: "t1",
        sheet: { features in
            features.taskCreation.open()
            features.taskCreation.setName("Quarterly planning")
            features.taskCreation.setProject(.existing(projectID(2)))
        }),
    Scenario(
        name: "sheet-task-new-default", tasks: fixtureTasks, active: fixtureActive, select: "t1",
        sheet: { features in
            features.taskCreation.open()
            features.taskCreation.setName("Quarterly planning")
        }, defaultProject: projectID(1)),
    Scenario(
        name: "sheet-task-new-first", tasks: [], active: nil, select: nil,
        sheet: { $0.taskCreation.open() }),
    Scenario(
        name: "sheet-task-new-project", tasks: fixtureTasks, active: fixtureActive, select: "t1",
        sheet: { features in
            features.taskCreation.open()
            features.taskCreation.setName("Quarterly planning")
            features.taskCreation.setProject(.new)
            features.taskCreation.setNewProjectName("Initech")
        }),
    Scenario(
        name: "sheet-task-new-project-taken", tasks: fixtureTasks, active: fixtureActive, select: "t1",
        sheet: { features in
            features.taskCreation.open()
            features.taskCreation.setName("Quarterly planning")
            features.taskCreation.setProject(.new)
            features.taskCreation.setNewProjectName("Globex")
            features.taskCreation.submit()
        }),
    // The fixture client saves the project and rejects the task.
    Scenario(
        name: "sheet-task-new-project-saved", tasks: fixtureTasks, active: fixtureActive, select: "t1",
        sheet: { features in
            features.taskCreation.open()
            features.taskCreation.setName("Quarterly planning")
            features.taskCreation.setProject(.new)
            features.taskCreation.setNewProjectName("Initech")
            features.taskCreation.submit()
        }),
    Scenario(
        name: "selected-tasks", tasks: fixtureTasks, active: fixtureActive, select: "t1",
        selectTogether: ["t2", "t4", "t5"]),
    Scenario(
        name: "selected-tasks-many", tasks: manyLongTasks, active: fixtureActive, select: "t1",
        selectTogether: Set(manyLongTasks.filter { !$0.archived }.map(\.id))),
    Scenario(
        name: "sheet-project-new-tasks", tasks: fixtureTasks, active: fixtureActive, select: "t1",
        selectTogether: ["t2", "t4", "t5"],
        sheet: { features in
            features.taskMove.openNewProject(for: ["t2", "t4", "t5"].map { fixtureTask($0) })
            features.taskMove.setNewProjectName("Initech")
        }),
    // A task without a project.
    Scenario(name: "no-project", tasks: fixtureTasks, active: fixtureActive, select: "t3"),
    Scenario(
        name: "sheet-project-new", tasks: fixtureTasks, active: fixtureActive, select: "t1",
        sheet: { features in
            features.taskMove.openNewProject(for: [fixtureTask("t1")])
            features.taskMove.setNewProjectName("Initech")
        }),
    Scenario(
        name: "sheet-project-new-taken", tasks: fixtureTasks, active: fixtureActive, select: "t1",
        sheet: { features in
            features.taskMove.openNewProject(for: [fixtureTask("t1")])
            features.taskMove.setNewProjectName("Globex")
            features.taskMove.submit()
        }),
    // The fixture client saves the project and rejects the move.
    Scenario(
        name: "sheet-project-new-saved", tasks: fixtureTasks, active: fixtureActive, select: "t1",
        sheet: { features in
            features.taskMove.openNewProject(for: [fixtureTask("t1")])
            features.taskMove.setNewProjectName("Initech")
            features.taskMove.submit()
        }),
    Scenario(
        name: "sheet-projects", tasks: fixtureTasks, active: fixtureActive, select: "t1",
        sheet: { $0.projectManagement.open() }),
    Scenario(
        name: "sheet-projects-empty", tasks: [], active: nil, select: nil,
        sheet: { $0.projectManagement.open() }),
    Scenario(
        name: "sheet-projects-add-taken", tasks: fixtureTasks, active: fixtureActive, select: "t1",
        sheet: { features in
            features.projectManagement.open()
            features.projectManagement.setNewName("Globex")
            features.projectManagement.add()
        }),
    Scenario(
        name: "sheet-projects-rename-taken", tasks: fixtureTasks, active: fixtureActive, select: "t1",
        sheet: { features in
            features.projectManagement.open()
            features.projectManagement.beginRename(fixtureProjects[0])
            features.projectManagement.setChangedName("Globex")
            features.projectManagement.saveRename()
        }, mustFitUITestWindow: true),
    // The context menu renames a task that isn't selected, so the badge takes t4's color, not t1's.
    Scenario(
        name: "sheet-task-rename", tasks: fixtureTasks, active: fixtureActive, select: "t1",
        sheet: { $0.taskRename.open(task: fixtureTask("t4")) }),
    // The fixture client rejects every write, so submitting shows the dialog's error.
    Scenario(
        name: "sheet-task-rename-error", tasks: fixtureTasks, active: fixtureActive, select: "t2",
        sheet: { features in
            features.taskRename.open(task: fixtureTask("t2"))
            features.taskRename.setName("Code review and pairing")
            features.taskRename.submit()
        }),
    Scenario(
        name: "sheet-task-archive", tasks: fixtureTasks, active: fixtureActive, select: "t3",
        sheet: { $0.taskArchiving.openArchive(task: fixtureTask("t3")) }),
    Scenario(
        name: "sheet-task-unarchive-error", tasks: fixtureTasks, active: fixtureActive, select: "t1",
        sheet: { $0.taskArchiving.unarchive(taskID: "t8") }),
    Scenario(
        name: "sheet-tasks-archive-inactive", tasks: fixtureTasks, active: fixtureActive, select: "t1",
        sheet: { $0.bulkTaskArchiving.open() }),
    Scenario(
        name: "sheet-tasks-archive-inactive-invalid", tasks: fixtureTasks, active: fixtureActive, select: "t1",
        sheet: { features in
            features.bulkTaskArchiving.open()
            features.bulkTaskArchiving.setDays("0")
        }),
    Scenario(
        name: "sheet-worklog-edit", tasks: fixtureTasks, active: fixtureActive, select: "t1",
        sheet: { $0.worklogCorrection.open(worklog: fixtureWorklog(2)) }),
    Scenario(
        name: "sheet-worklog-edit-running", tasks: fixtureTasks, active: fixtureActive, select: "t1",
        sheet: { $0.worklogCorrection.open(worklog: fixtureActive) }),
    Scenario(
        name: "sheet-worklog-edit-overnight", tasks: fixtureTasks, active: fixtureActive, select: "t3",
        sheet: { $0.worklogCorrection.open(worklog: fixtureWorklog(9), timezone: TimeZone(identifier: "UTC")!) }),
    Scenario(
        name: "sheet-worklog-delete", tasks: fixtureTasks, active: fixtureActive, select: "t1",
        sheet: { $0.worklogDeletion.open(worklog: fixtureWorklog(2)) }),
    Scenario(
        name: "sheet-worklog-move", tasks: sameNameTasks, active: fixtureActive, select: "t1",
        sheet: { $0.worklogMove.open(worklog: fixtureWorklog(2)) }),
    Scenario(
        name: "sheet-worklog-move-search", tasks: sameNameTasks, active: fixtureActive, select: "t1",
        sheet: { features in
            features.worklogMove.open(worklog: fixtureWorklog(2))
            features.worklogMove.setQuery("code")
        }),
    Scenario(
        name: "sheet-worklog-move-search-project", tasks: sameNameTasks, active: fixtureActive, select: "t1",
        sheet: { features in
            features.worklogMove.open(worklog: fixtureWorklog(2))
            features.worklogMove.setQuery("glo")
        }),
    Scenario(
        name: "sheet-worklog-move-no-projects", tasks: tasksWithoutProjects, active: fixtureActive, select: "t1",
        sheet: { $0.worklogMove.open(worklog: fixtureWorklog(2)) }, projects: []),
    Scenario(
        name: "sheet-worklog-move-running", tasks: fixtureTasks, active: fixtureActive, select: "t1",
        sheet: { $0.worklogMove.open(worklog: fixtureActive) }),
    Scenario(
        name: "sheet-worklog-split", tasks: fixtureTasks, active: fixtureActive, select: "t1",
        sheet: { $0.worklogSplit.open(worklog: fixtureWorklog(2)) }, mustFitUITestWindow: true),
    Scenario(
        name: "sheet-worklog-split-move", tasks: fixtureTasks, active: fixtureActive, select: "t1",
        sheet: { features in
            features.worklogSplit.open(worklog: fixtureWorklog(2))
            features.worklogSplit.setMovesHalf(true)
            features.worklogSplit.setMovedHalf(.later)
            features.worklogSplit.select(taskID: "t2")
        }, mustFitUITestWindow: true),
    Scenario(
        name: "sheet-worklog-split-running", tasks: fixtureTasks, active: fixtureActive, select: "t1",
        sheet: { $0.worklogSplit.open(worklog: fixtureActive) }, mustFitUITestWindow: true),
    // The tallest states: a running worklog with the destination list and the note about the running timer.
    Scenario(
        name: "sheet-worklog-split-running-move", tasks: fixtureTasks, active: fixtureActive, select: "t1",
        sheet: { features in
            features.worklogSplit.open(worklog: fixtureActive)
            features.worklogSplit.setMovesHalf(true)
            features.worklogSplit.setMovedHalf(.later)
            features.worklogSplit.select(taskID: "t2")
        }, mustFitUITestWindow: true),
    // The fixture client rejects every write, so confirming shows the dialog's error.
    Scenario(
        name: "sheet-worklog-split-running-move-error", tasks: fixtureTasks, active: fixtureActive, select: "t1",
        sheet: { features in
            features.worklogSplit.open(worklog: fixtureActive)
            features.worklogSplit.setMovesHalf(true)
            features.worklogSplit.setMovedHalf(.later)
            // The search selects its first result once it has loaded, and a split needs that selection.
            Timer.scheduledTimer(withTimeInterval: 0.5, repeats: false) { _ in
                MainActor.assumeIsolated { features.worklogSplit.submit() }
            }
        }, mustFitUITestWindow: true),
    // The split time lies outside the worklog, so the validation message replaces both halves.
    Scenario(
        name: "sheet-worklog-split-running-move-invalid", tasks: fixtureTasks, active: fixtureActive, select: "t1",
        sheet: { features in
            features.worklogSplit.open(worklog: fixtureActive)
            features.worklogSplit.setMovesHalf(true)
            features.worklogSplit.setSplitAt(Date().addingTimeInterval(-3 * hour))
        }, mustFitUITestWindow: true),
]

/// The projects of one fixture client, which keeps the ones a dialog creates.
private final class FixtureProjectList {
    var items: [ProjectItem] = []
}

// Conforms in an extension, because the methods in a declaration that names a nonisolated protocol lose the main actor.
extension FixtureClient: TrackerClient, ReportClient {}

private struct FixtureClient {
    let tasks: [TaskItem]
    let active: WorklogItem?
    var readsFail = false
    var overview = fixtureOverview
    var taskListFails = false
    private let projects = FixtureProjectList()

    init(tasks: [TaskItem], projects: [ProjectItem] = fixtureProjects, active: WorklogItem?) {
        self.tasks = tasks
        self.active = active
        self.projects.items = tasks.isEmpty ? [] : projects
    }

    private var resources: TaskListResources {
        TaskListResources(tasks: tasks, projects: projects.items, active: active)
    }

    private func unsupported() -> BridgeFailure { BridgeFailure(message: "The design snapshot is read-only.") }
    private func unreachable() -> BridgeFailure {
        BridgeFailure(message: "The tracker server can't be reached.", kind: "unavailable")
    }

    func openConfigured(_ settings: ConnectionSettings) async throws -> TaskListResources {
        if taskListFails { throw unreachable() }
        return resources
    }
    func test(_ settings: ConnectionSettings) async throws {}
    func connect(_ settings: ConnectionSettings) async throws -> TaskListResources { resources }
    func refreshTaskList(settings: ConnectionSettings) async throws -> TaskListResources {
        try await openConfigured(settings)
    }
    func refreshTaskListWithTotals(settings: ConnectionSettings, start: String, end: String, now: String)
        async throws -> TaskListTotalsRefresh
    {
        let ids = Set(tasks.map(\.id))
        return TaskListTotalsRefresh(
            taskList: resources, report: TrackerReport(rows: fixtureTotals.filter { ids.contains($0.taskId) }, now: now)
        )
    }
    func createTask(name: String, projectID: String?, occurredAt: String) async throws -> TaskCreationResult {
        throw unreachable()
    }
    /// Accepts any name but Globex, which another project has, so the snapshots show both errors of the dialogs that
    /// create a project.
    func createProject(name: String, occurredAt: String) async throws -> ProjectCommandResult {
        if name == "Globex" { throw BridgeFailure(message: "Another project already has this name") }
        let created = ProjectItem(id: projectID(4), name: name, archived: false)
        projects.items.append(created)
        return ProjectCommandResult(project: created)
    }
    func renameProject(projectID: String, expectedName: String, name: String, occurredAt: String) async throws
        -> ProjectCommandResult
    { throw BridgeFailure(message: "Another project already has this name") }
    func moveTask(taskID: String, expectedProjectID: String?, projectID: String?, occurredAt: String) async throws
        -> TaskCommandResult
    { throw unreachable() }
    func previewInactiveTasks(inactiveDays: Int, asOf: String) async throws -> InactiveTaskPreview {
        let inactive = tasks.filter { !$0.archived && ["t5", "t6", "t7"].contains($0.id) }
        return InactiveTaskPreview(asOf: asOf, inactiveDays: inactiveDays, tasks: inactive)
    }
    func archiveInactiveTasks(preview: InactiveTaskPreview) async throws -> InactiveTaskArchiveResult {
        throw unsupported()
    }
    func archiveTask(taskID: String, expectedName: String, occurredAt: String) async throws -> TaskCommandResult {
        throw unsupported()
    }
    func unarchiveTask(taskID: String, occurredAt: String) async throws -> TaskCommandResult { throw unsupported() }
    func renameTask(taskID: String, expectedName: String, name: String, occurredAt: String) async throws
        -> TaskCommandResult
    { throw unsupported() }
    func closeWorklogGaps(worklog: WorklogItem, start: String?, end: String?) async throws -> WorklogGapTimes {
        WorklogGapTimes(start: start, end: end)
    }
    func correctWorklog(expected: WorklogItem, replacementStart: String, replacementEnd: String?, occurredAt: String)
        async throws -> WorklogCorrectionResult
    { throw unsupported() }
    func searchTasks(query: String, project: SearchedProject) async throws -> [String] {
        tasks.filter { task in
            let isInProject =
                switch project {
                case .any: true
                case .withoutProject: task.projectId == nil
                case .project(let id): task.projectId == id
                }
            let project = projects.items.first { $0.id == task.projectId }
            return !task.archived && isInProject
                && (query.isEmpty || task.name.localizedCaseInsensitiveContains(query)
                    || project?.name.lowercased().hasPrefix(query.lowercased()) == true)
        }.map(\.id)
    }
    func moveCandidates(sourceTaskID: String, query: String) async throws -> [String] {
        try await searchTasks(query: query, project: .any).filter { $0 != sourceTaskID }
    }
    func moveWorklog(expected: WorklogItem, destinationTaskID: String) async throws -> WorklogMoveResult {
        throw unsupported()
    }
    func splitWorklog(expected: WorklogItem, splitAt: String, move: WorklogSplitMove?, occurredAt: String) async throws
        -> WorklogSplitResult
    { throw unsupported() }
    func deleteWorklog(expected: WorklogItem) async throws -> WorklogDeletionResult { throw unsupported() }
    func startTracking(taskID: String, expectedActiveID: String?, occurredAt: String) async throws
        -> TrackingCommandResult
    { throw unsupported() }
    func stopTracking(worklogID: String, occurredAt: String) async throws -> TrackingCommandResult {
        throw unsupported()
    }
    func pauseTracking(worklogID: String, occurredAt: String) async throws -> TrackingPauseResult {
        throw unsupported()
    }
    func resumeTracking(taskID: String, occurredAt: String) async throws -> TrackingCommandResult {
        throw unsupported()
    }
    func history(taskID: String, cursor: String?) async throws -> HistoryPage {
        if readsFail { throw unreachable() }
        return HistoryPage(worklogs: fixtureHistory.filter { $0.taskId == taskID }, nextCursor: nil, reset: false)
    }
    func dayOverview(timeZone: String, now: String) async throws -> DayOverview {
        if readsFail { throw unreachable() }
        return overview
    }
}

private struct FixedClock: TrackerClock {
    var now: Date { fixtureNow }
    var uptime: TimeInterval { 1000 }
}

private final class MemorySettings: ConnectionSettingsRepository {
    func load() -> ConnectionSettings? { .local }
    func save(_ settings: ConnectionSettings) {}
}

private final class MemoryDefaultProject: DefaultProjectRepository {
    private let projectID: String?
    init(_ projectID: String?) { self.projectID = projectID }
    func load() -> String? { projectID }
    func save(_ projectID: String?) {}
}

private final class MemoryPreferences: TrackingPreferencesRepository {
    func load() -> TrackingPreferences { TrackingPreferences() }
    func save(_ preferences: TrackingPreferences) {}
}

/// Stands in for the app runtime that `TrackerWindow` reads. The real one owns the Rust worker and the status item.
final class TrackerAppRuntime {
    let features: TrackerFeatures

    init(features: TrackerFeatures) {
        self.features = features
    }

    func installSceneOpener(_ openWindow: OpenWindowAction) {}
}

private func spinRunLoop(_ seconds: TimeInterval) {
    // fixed-wait: SwiftUI has no signal for a finished animation, and a picture taken too early only looks wrong.
    RunLoop.main.run(until: Date().addingTimeInterval(seconds))
}

/// The app's default window size and the minimum content size that `TrackerWindow` allows.
private let windowSizes = [NSSize(width: 1100, height: 760), NSSize(width: 760, height: 480)]

/// The window that the native UI tests get on the CI runner. A sheet can't be taller than its window.
private let uiTestWindowSize = NSSize(width: 1024, height: 674)

/// The least gap, in points, between a sheet's bottom edge and its window's bottom edge in `uiTestWindowSize`, so a
/// larger system font or one more line of text doesn't push the footer buttons out of the window.
private let sheetFitMargin: CGFloat = 24

/// Returns the PNG, whether it's flat (drawn in-process without glass because the screen was locked) and the gap
/// between the sheet's bottom edge and the window's bottom edge, or `nil` without a sheet.
private func render(_ scenario: Scenario, appearance: NSAppearance.Name, size: NSSize, to directory: URL) throws
    -> (url: URL, flat: Bool, sheetGap: CGFloat?)
{
    var client = FixtureClient(tasks: scenario.tasks, projects: scenario.projects, active: scenario.active)
    client.readsFail = scenario.readsFail
    client.overview = scenario.overview
    let features = TrackerFeatures(
        client: client, rules: RustWorklogRules(), clock: FixedClock(), scheduler: RunLoopTrackerScheduler(),
        settings: MemorySettings(), trackingPreferences: MemoryPreferences(),
        defaultProject: MemoryDefaultProject(scenario.defaultProject), reports: client, calendar: fixtureCalendar)
    let runtime = TrackerAppRuntime(features: features)
    features.sync.start()
    features.sync.setWindowVisible(true)
    spinRunLoop(0.5)
    for group in features.taskGroups.groups where scenario.collapsed.contains(group.title) {
        features.taskGroups.toggle(group)
    }
    if let select = scenario.select { features.navigation.showTask(id: select) }
    if let filter = scenario.filter { features.taskGroups.show(only: filter) }
    if !scenario.selectTogether.isEmpty { features.navigation.select(scenario.selectTogether) }
    spinRunLoop(0.5)
    if let daysAgo = scenario.overviewDaysAgo {
        features.navigation.showDayOverview()
        spinRunLoop(0.5)
        for _ in 0..<daysAgo { features.dayOverview.selectPreviousDay() }
        spinRunLoop(0.5)
    }

    let root = TrackerWindow(runtime: runtime)
        .environment(features.taskCatalog)
        .environment(features.taskGroups)
        .environment(features.navigation)
        .environment(features.worklogHistory)
        .environment(features.connection)
        .environment(features.tracking)
        .environment(features.trackingPill)
        .environment(features.dailyTotals)
        .environment(features.trackingAutomation)
        .environment(features.taskRename)
        .environment(features.taskArchiving)
        .environment(features.projects)
        .environment(features.taskCreation)
        .environment(features.taskMove)
        .environment(features.projectManagement)
        .environment(features.worklogDeletion)
        .environment(features.worklogMove)
        .environment(features.worklogSplit)
        .environment(features.bulkTaskArchiving)
        .environment(features.worklogCorrection)
        .environment(features.dayOverview)
        .environment(features.presentationGate)
        .environment(\.iconButtonsShowHover, scenario.showsHover)

    let controller = NSHostingController(rootView: root)
    controller.sceneBridgingOptions = [.toolbars, .title]
    let window = OffscreenWindow(
        contentRect: NSRect(origin: offscreenOrigin, size: size),
        styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
        backing: .buffered, defer: false)
    window.titlebarAppearsTransparent = true
    window.toolbarStyle = .unified
    NSApplication.shared.appearance = NSAppearance(named: appearance)
    window.appearance = NSAppearance(named: appearance)
    window.contentViewController = controller
    window.setContentSize(size)
    window.setFrameOrigin(offscreenOrigin)
    window.orderFrontRegardless()
    spinRunLoop(1.5)
    if let worklog = scenario.selectedWorklog {
        features.dayOverview.selectWorklog(worklogID(worklog))
        spinRunLoop(1)
    }
    if let sheet = scenario.sheet {
        sheet(features)
        spinRunLoop(1.5)
    }
    try requireOffscreen(scenario.name)
    let sheetGap = window.attachedSheet.map { $0.frame.minY - window.frame.minY }
    if let attached = window.attachedSheet, let sheetGap {
        let report = "fit: \(scenario.name) window \(Int(window.frame.width))x\(Int(window.frame.height)) "
            + "sheet \(Int(attached.frame.width))x\(Int(attached.frame.height)) bottom gap \(Int(sheetGap))"
        print(report)
    }

    // The check after the capture catches a screen that locked during it, which leaves the image blank.
    let lockedBefore = isScreenLocked()
    // A sheet that the window server doesn't return fails the whole capture, so no PNG shows the window without it.
    let image = lockedBefore ? nil : windowServerImage(of: window).flatMap { base -> CGImage? in
        guard let sheet = window.attachedSheet else { return base }
        return windowServerImage(of: sheet).map { composite($0, from: sheet, over: base, of: window) }
    }
    let lockedAfter = isScreenLocked()
    let flat: Bool
    var bitmap: NSBitmapImageRep
    if let image, !lockedAfter {
        flat = false
        bitmap = NSBitmapImageRep(cgImage: image)
    } else if lockedBefore || lockedAfter {
        flat = true
        bitmap = try inProcessImage(of: window)
        if let sheet = window.attachedSheet, let base = bitmap.cgImage, let overlay = try inProcessImage(of: sheet).cgImage
        {
            bitmap = NSBitmapImageRep(cgImage: composite(overlay, from: sheet, over: base, of: window))
        }
    } else {
        throw BridgeFailure(message: "The window server returned no image for the snapshot window.")
    }
    let suffix = appearance == .darkAqua ? "dark" : "light"
    // The file name uses the window's final size, because SwiftUI adds the toolbar to the content's minimum height.
    let captured = window.frame.size
    func snapshotURL(flat: Bool) -> URL {
        directory.appendingPathComponent(
            "\(scenario.name)-\(suffix)\(flat ? "-flat" : "")-\(Int(captured.width))x\(Int(captured.height)).png")
    }
    let url = snapshotURL(flat: flat)
    guard let png = bitmap.representation(using: .png, properties: [:]) else {
        throw BridgeFailure(message: "AppKit couldn't encode the snapshot as a PNG.")
    }
    // A capture of the other kind from an earlier run would show older code next to this one. Deleting it first means
    // a failed delete leaves no new PNG that the flat-capture report would miss.
    let other = snapshotURL(flat: !flat)
    if FileManager.default.fileExists(atPath: other.path) { try FileManager.default.removeItem(at: other) }
    try png.write(to: url)
    print(url.path)
    window.orderOut(nil)
    window.close()
    features.sync.setWindowVisible(false)
    return (url, flat, sheetGap)
}

/// A Quick Track dialog state to render: the running worklog, the typed query and the arrow presses after it.
private struct QuickTrackScenario {
    let name: String
    let active: WorklogItem?
    var query = ""
    var moves: [Bool] = []
    /// Whether Tab opens the since step after the moves, and the time typed into it.
    var since = false
    var typed = ""
    var earlier = 0
    var interval = SwitchTimeInterval.fifteen
    /// Whether the tracker can't be reached since the app started.
    var outage = false
    var tasks = fixtureTasks
    var projects = fixtureProjects
    /// Presses Return after the moves.
    var submits = false
    /// The saved default project.
    var defaultProject: String? = nil
    /// Renders the Settings window instead of the dialog.
    var settings = false
}

private let tasksWithoutProjects = fixtureTasks.map {
    TaskItem(id: $0.id, name: $0.name, archived: $0.archived, latestStart: $0.latestStart)
}

private let manyProjects =
    fixtureProjects
    + ["Internal", "Initech", "Nordlicht", "Northwind B2B", "Novum", "Stark", "Support North"].enumerated().map {
        ProjectItem(id: projectID(10 + $0.offset), name: $0.element, archived: false)
    }

/// A task in every project, and the fixture's tasks without one.
private let manyProjectTasks =
    fixtureTasks
    + manyProjects.enumerated().map { index, project in
        TaskItem(
            id: "p\(index)", name: "Planning \(index + 1)", archived: false,
            latestStart: stamp(-Double(index + 2) * day),
            projectId: project.id)
    }

private let quickTrackScenarios: [QuickTrackScenario] = [
    QuickTrackScenario(name: "quick-track-tracking", active: fixtureActive),
    QuickTrackScenario(name: "quick-track-header", active: fixtureActive, moves: [false]),
    QuickTrackScenario(name: "quick-track-search", active: fixtureActive, query: "re"),
    QuickTrackScenario(name: "quick-track-idle", active: nil, moves: [true, true]),
    QuickTrackScenario(name: "quick-track-unavailable", active: fixtureActive, outage: true),
    QuickTrackScenario(name: "quick-track-create", active: nil, query: "Quarterly planning"),
    QuickTrackScenario(
        name: "quick-track-create-default", active: nil, query: "Quarterly planning", defaultProject: projectID(1)),
    QuickTrackScenario(
        name: "quick-track-create-default-long", active: nil,
        query: "Prepare the quarterly planning workshop for the whole team", defaultProject: projectID(2)),
    QuickTrackScenario(
        name: "quick-track-no-projects", active: fixtureActive, tasks: tasksWithoutProjects, projects: []),
    QuickTrackScenario(
        name: "quick-track-projects-many", active: nil, tasks: manyProjectTasks,
        projects: manyProjects),
    QuickTrackScenario(name: "quick-track-project-one", active: fixtureActive, query: "team #no project"),
    QuickTrackScenario(
        name: "quick-track-project-several", active: fixtureActive, query: "review #nor", projects: manyProjects),
    QuickTrackScenario(name: "quick-track-project-unpicked", active: fixtureActive, query: "#", projects: manyProjects),
    QuickTrackScenario(name: "quick-track-project-create", active: fixtureActive, query: "release notes #glo"),
    QuickTrackScenario(name: "quick-track-project-new", active: fixtureActive, query: "release notes #Initech"),
    // The fixture client saves the project and rejects the task.
    QuickTrackScenario(
        name: "quick-track-project-task-failed", active: fixtureActive, query: "release notes #Initech", moves: [true],
        submits: true),
    QuickTrackScenario(name: "quick-track-since", active: fixtureActive, query: "review", since: true),
    QuickTrackScenario(name: "settings", active: fixtureActive, settings: true),
    QuickTrackScenario(
        name: "settings-default-project", active: fixtureActive, interval: .ten, defaultProject: projectID(2),
        settings: true),
    QuickTrackScenario(name: "quick-track-since-interval-10", active: fixtureActive, query: "review", since: true, interval: .ten),
    QuickTrackScenario(name: "quick-track-since-earlier", active: fixtureActive, query: "review", since: true, earlier: 2),
    QuickTrackScenario(name: "quick-track-since-typed", active: fixtureActive, query: "review", since: true, typed: "-20"),
    QuickTrackScenario(name: "quick-track-since-problem", active: fixtureActive, query: "review", since: true, typed: "-90"),
    // This task's latest worklog overlaps the running one, which rules out the earlier times.
    QuickTrackScenario(name: "quick-track-since-overlap", active: fixtureActive, query: "inbox", since: true),
    QuickTrackScenario(name: "quick-track-since-typed-time", active: fixtureActive, query: "review", since: true, typed: "16:05"),
]

/// Defaults of their own, so the snapshots never show this Mac's settings.
private let snapshotDefaults = UserDefaults(suiteName: "tt-design-snapshots")!

private func menuBarPreferences(_ features: TrackerFeatures) -> MenuBarPreferencesStore {
    MenuBarPreferencesStore(
        preferences: UserDefaultsMenuBarPreferences(defaults: snapshotDefaults),
        menu: TrackerMenuPresentationObserver(sources: features.menuSources, showDailyTotal: true),
        menuBar: features.menuBar)
}

/// Renders the Quick Track dialog in a borderless offscreen window over a plain backdrop, which stands in for the
/// app below it.
private func renderQuickTrack(_ scenario: QuickTrackScenario, appearance: NSAppearance.Name, to directory: URL)
    throws -> (url: URL, flat: Bool)
{
    var client = FixtureClient(tasks: scenario.tasks, projects: scenario.projects, active: scenario.active)
    client.taskListFails = scenario.outage
    client.readsFail = scenario.outage
    let features = TrackerFeatures(
        client: client, rules: RustWorklogRules(), clock: FixedClock(), scheduler: RunLoopTrackerScheduler(),
        settings: MemorySettings(), trackingPreferences: MemoryPreferences(),
        defaultProject: MemoryDefaultProject(scenario.defaultProject), reports: client,
        calendar: Calendar(identifier: .gregorian))
    features.sync.start()
    spinRunLoop(0.5)
    features.quickTrack.open()
    spinRunLoop(0.3)
    if !scenario.query.isEmpty { features.quickTrack.setQuery(scenario.query) }
    spinRunLoop(0.3)
    for down in scenario.moves { features.quickTrack.moveHighlight(down: down) }
    if scenario.submits {
        features.quickTrack.activate()
        spinRunLoop(0.5)
    }
    features.quickTrack.setSwitchTimeInterval(scenario.interval)
    if scenario.since {
        features.quickTrack.beginSince()
        for _ in 0..<scenario.earlier { features.quickTrack.moveSince(earlier: true) }
        if !scenario.typed.isEmpty { features.quickTrack.setFieldText(scenario.typed) }
    }
    let dialog: AnyView =
        scenario.settings
        ? AnyView(
            SettingsView(connection: features.connection, client: client)
                .environment(features.connection)
                .environment(features.trackingAutomation)
                .environment(features.taskCatalog)
                .environment(features.projects)
                .environment(features.quickTrack)
                .environment(menuBarPreferences(features))
                .environment(
                    GlobalShortcutsStore(preferences: UserDefaultsGlobalShortcutPreferences(defaults: snapshotDefaults))
                ))
        : AnyView(QuickTrackView(store: features.quickTrack))
    let root = dialog
        .background(Color(nsColor: .windowBackgroundColor))
    let hosting = NSHostingView(rootView: root)
    let size = hosting.fittingSize
    let window = OffscreenWindow(
        contentRect: NSRect(origin: offscreenOrigin, size: size), styleMask: [.borderless],
        backing: .buffered, defer: false)
    NSApplication.shared.appearance = NSAppearance(named: appearance)
    window.appearance = NSAppearance(named: appearance)
    window.contentView = hosting
    window.setFrameOrigin(offscreenOrigin)
    window.orderFrontRegardless()
    spinRunLoop(1)
    try requireOffscreen(scenario.name)
    // A locked screen or a failed window server capture falls back to drawing in-process, which loses the glass.
    let image = isScreenLocked() ? nil : windowServerImage(of: window)
    let flat = image == nil || isScreenLocked()
    let bitmap: NSBitmapImageRep
    if let image, !flat {
        bitmap = NSBitmapImageRep(cgImage: image)
    } else {
        bitmap = try inProcessImage(of: window)
    }
    let suffix = appearance == .darkAqua ? "dark" : "light"
    func snapshotURL(flat: Bool) -> URL {
        directory.appendingPathComponent("\(scenario.name)-\(suffix)\(flat ? "-flat" : "").png")
    }
    let url = snapshotURL(flat: flat)
    guard let png = bitmap.representation(using: .png, properties: [:]) else {
        throw BridgeFailure(message: "AppKit couldn't encode the snapshot as a PNG.")
    }
    // A capture of the other kind from an earlier run would show older code next to this one.
    let other = snapshotURL(flat: !flat)
    if FileManager.default.fileExists(atPath: other.path) { try FileManager.default.removeItem(at: other) }
    try png.write(to: url)
    print(url.path)
    window.orderOut(nil)
    window.close()
    features.quickTrack.close()
    return (url, flat)
}

private let offscreenOrigin = NSPoint(x: -20000, y: -20000)

/// AppKit moves a titled window back onto a screen when it's shown or resized, and slides it there when a sheet opens.
/// That put the snapshot windows on the user's desktop and in the way of other projects' UI tests. Ignoring both leaves
/// the window and its sheet offscreen, and the window server still renders them.
private final class OffscreenWindow: NSWindow {
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
    override func setFrameOrigin(_ point: NSPoint) { super.setFrameOrigin(offscreenOrigin) }
}

/// This process doesn't take the screen lock, so a window on the screen would disturb the UI tests that hold it.
private func requireOffscreen(_ scenario: String) throws {
    guard NSApplication.shared.windows.allSatisfy({ !$0.isVisible || $0.screen == nil }) else {
        throw BridgeFailure(message: "A window of the snapshot \(scenario) is on the screen. Keep it offscreen.")
    }
}

private typealias WindowImageFunction = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?

/// Asks the window server for the window's pixels, which include the glass sidebar and vibrant text that drawing the
/// views into a bitmap can't reproduce. The SDK hides `CGWindowListCreateImage`, but it still exists, and a process
/// may capture its own windows without the Screen Recording permission.
private func windowServerImage(of window: NSWindow) -> CGImage? {
    let handle = dlopen("/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics", RTLD_NOW)
    guard let symbol = dlsym(handle, "CGWindowListCreateImage") else { return nil }
    let createImage = unsafeBitCast(symbol, to: WindowImageFunction.self)
    let includingWindow: UInt32 = 1 << 3
    let boundsIgnoreFraming: UInt32 = 1 << 0
    let bestResolution: UInt32 = 1 << 3
    return createImage(
        .null, includingWindow, UInt32(window.windowNumber), boundsIgnoreFraming | bestResolution
    )?.takeRetainedValue()
}

/// Draws a sheet's image over its window's image at the sheet's position. Both images have the same scale.
private func composite(_ overlay: CGImage, from sheet: NSWindow, over base: CGImage, of window: NSWindow) -> CGImage {
    let scale = CGFloat(base.width) / window.frame.width
    guard
        let context = CGContext(
            data: nil, width: base.width, height: base.height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { return base }
    let canvas = CGRect(x: 0, y: 0, width: base.width, height: base.height)
    context.draw(base, in: canvas)
    // Core Graphics counts from the bottom left, like the window frames.
    let origin = CGPoint(
        x: (sheet.frame.minX - window.frame.minX) * scale, y: (sheet.frame.minY - window.frame.minY) * scale)
    context.draw(overlay, in: CGRect(origin: origin, size: CGSize(width: overlay.width, height: overlay.height)))
    return context.makeImage() ?? base
}

/// Draws the window's views into a bitmap. It works while the screen is locked, but only the window server composites
/// glass, so the sidebar list and the toolbar lose their glass, selection, and colors. `CALayer.render(in:)` is worse:
/// it leaves the whole sidebar blank.
private func inProcessImage(of window: NSWindow) throws -> NSBitmapImageRep {
    guard let frameView = window.contentView?.superview,
        let bitmap = frameView.bitmapImageRepForCachingDisplay(in: frameView.bounds)
    else {
        throw BridgeFailure(message: "AppKit couldn't create a bitmap for the snapshot window.")
    }
    frameView.cacheDisplay(in: frameView.bounds, to: bitmap)
    return bitmap
}

/// The window server stops compositing while the screen is locked and returns blank images. The run checks before and
/// after each capture, because the screen can lock while it runs.
private func isScreenLocked() -> Bool {
    let session = CGSessionCopyCurrentDictionary() as? [String: Any]
    return session?["CGSSessionScreenIsLocked"] as? Bool == true
}

/// Agents read this to tell the user which design checks the flat snapshots can't support.
private func reportFlatSnapshots(_ files: [URL]) {
    let names = files.map { "  \($0.lastPathComponent)" }.joined(separator: "\n")
    let message = """
        The screen was locked or the window server returned no image, so it didn't draw the snapshot window. \
        These \(files.count) snapshots \
        were drawn in-process instead and have "-flat" in their names:
        \(names)
        The detail pane, the worklog history, the sidebar's daily total and bar, the Active/Archived picker, and \
        the connection footer look as they do in the app. Content inside the glass is wrong: the sidebar and \
        toolbar have no glass, the selected task row is a solid black bar that hides its name and time, the task \
        color dots in the list and the tracking pill are white, and in dark mode the task list and pill text is \
        dark on a dark background. Don't judge the task list, the tracking pill, glass, vibrancy, or contrast \
        against the glass from these snapshots. Tell the user that these checks were skipped because the screen \
        was locked or the capture failed, or ask them to unlock the Mac and run the script again.

        """
    FileHandle.standardError.write(Data(message.utf8))
}

@main
struct DesignSnapshots {
    static func main() throws {
        let app = NSApplication.shared
        // Prohibited keeps the snapshot process out of the Dock and away from keyboard focus.
        app.setActivationPolicy(.prohibited)
        let arguments = CommandLine.arguments
        let directory = URL(fileURLWithPath: arguments.count > 1 ? arguments[1] : "design-snapshots")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var flatFiles: [URL] = []
        var misfits: [String] = []
        // A later capture can fail, and the agent still needs to know which checks the earlier flat ones skip.
        defer { if !flatFiles.isEmpty { reportFlatSnapshots(flatFiles) } }
        let onlyQuickTrack = arguments.count > 2 && arguments[2] == "--quick-track"
        // SNAPSHOT_FILTER limits the run to scenarios whose name starts with it, such as "sheet-".
        let filter = ProcessInfo.processInfo.environment["SNAPSHOT_FILTER"] ?? ""
        for scenario in quickTrackScenarios where scenario.name.hasPrefix(filter) {
            for appearance in [NSAppearance.Name.aqua, .darkAqua] {
                let (url, flat) = try renderQuickTrack(scenario, appearance: appearance, to: directory)
                if flat { flatFiles.append(url) }
            }
        }
        if onlyQuickTrack { return }
        for scenario in scenarios where scenario.name.hasPrefix(filter) {
            for appearance in [NSAppearance.Name.aqua, .darkAqua] {
                // A sheet looks the same at the window sizes, so its scenarios use the default size only, plus the UI test window
                // when they must fit it.
                let sizes =
                    scenario.sheet == nil
                    ? windowSizes : scenario.mustFitUITestWindow ? [windowSizes[0], uiTestWindowSize] : [windowSizes[0]]
                for size in sizes {
                    let (url, flat, sheetGap) = try render(
                        scenario, appearance: appearance, size: size, to: directory)
                    if flat { flatFiles.append(url) }
                    if size == uiTestWindowSize, let sheetGap, sheetGap < sheetFitMargin {
                        misfits.append("\(url.lastPathComponent): the sheet ends \(Int(sheetGap)) pt above the bottom")
                    }
                }
            }
        }
        if !misfits.isEmpty {
            throw BridgeFailure(
                message: "These sheets come closer than \(Int(sheetFitMargin)) pt to the bottom of the "
                    + "\(Int(uiTestWindowSize.width))x\(Int(uiTestWindowSize.height)) UI test window:\n"
                    + misfits.joined(separator: "\n"))
        }
    }
}

enum TrackerSceneID {
    static let tracker = "tracker"
    static let settings = "settings"
}
