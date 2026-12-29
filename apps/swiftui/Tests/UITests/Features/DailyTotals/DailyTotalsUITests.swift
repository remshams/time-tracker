import XCTest

@MainActor
final class DailyTotalsUITests: TrackerUITestCase {
    func testCompletedArchivedAndZeroTotalsMatchCLIReport() throws {
        let first = try fixture.create("Completed total")
        let archived = try fixture.create("Archived total")
        let unused = try fixture.create("Zero total")
        let now = Date()
        try completedToday(first, duration: 120)
        try completedToday(archived)
        try fixture.archive(archived)
        let day = try XCTUnwrap(Calendar.current.dateInterval(of: .day, for: now))
        let report = try fixture.reports(start: day.start, end: day.end, at: now)
        launch()
        assertSidebarTotal(first, report: report)
        XCTAssertTrue(taskRow(unused).exists)
        XCTAssertFalse(element("task-sidebar.total.\(unused.id)").exists, "A task without time today shows no total.")
        showTab("Archived")
        assertSidebarTotal(archived, report: report)
        waitUntil("The status item total matches the CLI report") {
            self.statusButton.value as? String == self.spokenMinuteTotal(report.totalMicroseconds)
        }
        openStatusMenu()
        for task in [first, archived] {
            let expected = spokenTotal(report.rows.first { $0.task.id == task.id }?.durationMicroseconds ?? 0)
            XCTAssertTrue(menuTask(task).label.contains(expected))
        }
        dismissStatusMenu()
    }

    func testTodaySummarySplitsTheDayAndItsSegmentsShowTheirTasks() throws {
        let first = try fixture.create("A larger share")
        let archived = try fixture.create("B archived share")
        let second = try fixture.create("C smaller share")
        let unshared = try fixture.create("D no share")
        try completedToday(first, duration: 180)
        try completedToday(archived, duration: 120)
        try completedToday(second, duration: 60)
        try fixture.archive(archived)
        let now = Date()
        let day = try XCTUnwrap(Calendar.current.dateInterval(of: .day, for: now))
        let report = try fixture.reports(start: day.start, end: day.end, at: now)
        launch()
        let summary = element("today-summary.total")
        let spoken = spokenTotal(report.totalMicroseconds)
        let shown = windowDuration(report.totalMicroseconds)
        // VoiceOver reads the spoken total; the text shows the clock form.
        let showsTotal = {
            let texts = [summary.label, summary.value as? String ?? ""]
            return texts.contains { $0.contains(spoken) || $0.contains(shown) }
        }
        waitUntil("The summary shows today's total") { summary.exists && showsTotal() }
        XCTAssertTrue(
            showsTotal(),
            "Expected \(spoken) or \(shown), got label \(summary.label), value \(String(describing: summary.value))")
        let shares = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH %@", "today-summary.share."))
        waitUntil("Each task with time today has one segment") { shares.count == 3 }
        // Right after midnight `completedToday` shortens the worklogs, so the report decides the expected order:
        // largest first, then by name.
        let seconds = { (task: FixtureTask) -> Int64 in
            (report.rows.first { $0.task.id == task.id }?.durationMicroseconds ?? 0) / 1_000_000
        }
        let expected = [first, archived, second].sorted {
            seconds($0) != seconds($1) ? seconds($0) > seconds($1) : $0.name < $1.name
        }
        XCTAssertEqual(
            (0..<shares.count).map { shares.element(boundBy: $0).identifier },
            expected.map { "today-summary.share.\($0.id)" },
            "The largest share comes first.")
        let firstShare = element("today-summary.share.\(first.id)")
        XCTAssertTrue(firstShare.label.hasPrefix("\(first.name), "))
        XCTAssertTrue(firstShare.label.hasSuffix(" percent"))

        select(unshared)
        firstShare.click()
        waitUntil("A segment selects its task") { self.element("task-details.task.\(first.id)").exists }
        element("today-summary.share.\(archived.id)").click()
        waitUntil("An archived task's segment opens the Archived tab") {
            self.element("task-details.task.\(archived.id)").exists && self.taskRow(archived).exists
        }
    }

    func testTheSummaryFiltersTheSidebarByProject() throws {
        let acme = try fixture.createProject("Acme")
        let globex = try fixture.createProject("Globex")
        let timed = try fixture.create("Checkout redesign", in: acme)
        let untimed = try fixture.create("Code review", in: globex)
        let loose = try fixture.create("Hiring interviews")
        try completedToday(timed)
        launch()
        XCTAssertTrue(taskRow(untimed).waitForExistence(timeout: timeout))

        let name = element("today-summary.project.\(acme.id)")
        name.click()
        waitUntil("Only the clicked project's task shows") {
            self.taskRow(timed).exists && !self.taskRow(untimed).exists && !self.taskRow(loose).exists
        }
        name.click()
        waitUntil("A second click shows all tasks") { self.taskRow(untimed).exists && self.taskRow(loose).exists }

        let filter = element("today-summary.filter")
        filter.click()
        let withoutTime = app.menuItems["Globex"]
        XCTAssertTrue(withoutTime.waitForExistence(timeout: timeout), "The menu lists a project without time today.")
        withoutTime.click()
        waitUntil("Only the chosen project's task shows") {
            self.taskRow(untimed).exists && !self.taskRow(timed).exists && !self.taskRow(loose).exists
        }
        filter.click()
        app.menuItems["All projects"].click()
        waitUntil("The menu shows all tasks again") { self.taskRow(timed).exists && self.taskRow(loose).exists }
    }

    private func spokenTotal(_ microseconds: Int64) -> String {
        spokenDuration(Int(microseconds / 1_000_000))
    }

    private func assertSidebarTotal(_ task: FixtureTask, report: FixtureReport) {
        let seconds = report.rows.first { $0.task.id == task.id }?.durationMicroseconds ?? 0
        let label = "Today's total: \(windowDuration(seconds))"
        waitUntil("The sidebar total for \(task.name) matches the CLI") {
            self.taskRow(task).staticTexts[label].exists
        }
    }

    /// The status item's total as VoiceOver reads it, in whole minutes, such as "2 minutes" or "0 minutes".
    private func spokenMinuteTotal(_ microseconds: Int64) -> String {
        let minutes = Int(microseconds / 60_000_000)
        return minutes == 0 ? "0 minutes" : spokenDuration(minutes * 60)
    }
}
