import XCTest

@MainActor
class DayOverviewUITests: TrackerUITestCase {
    func testTheSummaryShowsTodaysBlocksAndTotalAndTheKeysStepThroughTheDays() throws {
        // The fixture, the overview and the test must share one local day.
        let calendar = Calendar.current
        let day = try XCTUnwrap(calendar.dateInterval(of: .day, for: Date()))
        try XCTSkipIf(
            Date().timeIntervalSince(day.start) < 1800 || day.end.timeIntervalSince(Date()) < 300,
            "The test doesn't run within 30 minutes after or 5 minutes before midnight.")
        let task = try fixture.create("Overview today")
        let earlierTask = try fixture.create("Overview earlier")
        let today = try completedToday(task, duration: 600)
        let twoDaysAgo = day.start.addingTimeInterval(-2 * 86400 + 10 * 3600)
        let earlier = try fixture.completed(
            earlierTask, start: twoDaysAgo, end: twoDaysAgo.addingTimeInterval(3600))
        let report = try fixture.reports(start: day.start, end: day.end)
        let total = Int(report.totalMicroseconds / 1_000_000)
        launch()

        element("today-summary.total").click()
        let title = element("day-overview.title")
        waitUntil("Clicking the summary shows today") { self.displayed(title) == "Today" }
        let todayBlock = element("day-overview.block.\(today.id)@\(localDate(day.start))")
        waitUntil("Today's worklog shows as a block") { todayBlock.exists }
        XCTAssertTrue(todayBlock.label.hasPrefix("\(task.name), "), todayBlock.label)
        XCTAssertTrue(todayBlock.label.hasSuffix(", 10 minutes"), todayBlock.label)
        let todayChip = element("day-overview.day.\(localDate(day.start))")
        XCTAssertTrue(
            todayChip.label.hasSuffix(", \(spokenDuration(total))"),
            "Expected today's total \(spokenDuration(total)), got \(todayChip.label)")

        app.typeKey("[", modifierFlags: .command)
        waitUntil("⌘[ steps to yesterday") { self.displayed(title) == "Yesterday" }
        XCTAssertTrue(element("day-overview.empty").waitForExistence(timeout: timeout))
        app.typeKey("[", modifierFlags: .command)
        let weekday = weekdayName(twoDaysAgo)
        waitUntil("⌘[ steps to the day before yesterday") { self.displayed(title) == weekday }
        let earlierBlock = element("day-overview.block.\(earlier.id)@\(localDate(twoDaysAgo))")
        waitUntil("The earlier day shows its worklog") { earlierBlock.exists }
        XCTAssertTrue(earlierBlock.label.hasPrefix("\(earlierTask.name), "), earlierBlock.label)
        XCTAssertFalse(todayBlock.exists, "Today's block leaves with today.")

        app.typeKey("]", modifierFlags: .command)
        waitUntil("⌘] steps forward to yesterday") { self.displayed(title) == "Yesterday" }
        app.typeKey("t", modifierFlags: .command)
        waitUntil("⌘T goes back to today") { self.displayed(title) == "Today" && todayBlock.exists }
    }

    func testCommandZeroShowsTheOverviewAndATaskLeavesIt() throws {
        let task = try fixture.create("Overview shortcut")
        launch()
        select(task)

        app.typeKey("0", modifierFlags: .command)
        let overview = element("day-overview")
        waitUntil("⌘0 shows the day overview") { overview.exists }
        XCTAssertFalse(element("task-details.task.\(task.id)").exists)
        XCTAssertTrue(element("day-overview.empty").waitForExistence(timeout: timeout))

        select(task)
        waitUntil("Selecting a task leaves the overview") { !overview.exists }
    }

    private func displayed(_ element: XCUIElement) -> String {
        guard element.exists else { return "" }
        return element.value as? String ?? element.label
    }

    /// The local date as the overview names its days, such as "2026-12-09".
    private func localDate(_ date: Date) -> String {
        let parts = Calendar.current.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    /// The weekday as the app names it in the en_US locale the tests launch with, such as "Monday".
    private func weekdayName(_ date: Date) -> String {
        date.formatted(Date.FormatStyle(locale: Locale(identifier: "en_US")).weekday(.wide))
    }
}

@MainActor
final class ServerDayOverviewUITests: DayOverviewUITests {
    override var fixtureSource: TrackerFixture.Source { .server }
}
