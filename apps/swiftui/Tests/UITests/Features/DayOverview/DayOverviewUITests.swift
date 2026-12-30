import XCTest

@MainActor
final class DayOverviewUITests: TrackerUITestCase {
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
        XCTAssertLessThan(
            earlierBlock.frame.height, element("day-overview.timeline").frame.height / 2,
            "The only block of a day has its own accessibility frame, not the timeline's.")
        earlierBlock.click()
        let summary = element("day-overview.inspector.summary")
        waitUntil("Clicking the block selects its worklog") { summary.exists }
        // The worklog ends at 11:00 and the axis at 18:00, so nothing lies this far down.
        element("day-overview.timeline").coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.75)).click()
        waitUntil("Clicking empty space clears the selection") { !summary.exists }

        app.typeKey("]", modifierFlags: .command)
        waitUntil("⌘] steps forward to yesterday") { self.displayed(title) == "Yesterday" }
        app.typeKey("t", modifierFlags: .command)
        waitUntil("⌘T goes back to today") { self.displayed(title) == "Today" && todayBlock.exists }
    }

    func testDeletingTheSelectedBlockRemovesItAndUpdatesTheTotals() throws {
        // The fixture, the overview and the test must share one local day.
        let day = try XCTUnwrap(Calendar.current.dateInterval(of: .day, for: Date()))
        try XCTSkipIf(
            Date().timeIntervalSince(day.start) < 1800 || day.end.timeIntervalSince(Date()) < 300,
            "The test doesn't run within 30 minutes after or 5 minutes before midnight.")
        let keptTask = try fixture.create("Overview kept")
        let removedTask = try fixture.create("Overview removed")
        let end = Date().addingTimeInterval(-60)
        let kept = try fixture.completed(keptTask, start: end.addingTimeInterval(-600), end: end)
        let removed = try fixture.completed(
            removedTask, start: end.addingTimeInterval(-1500), end: end.addingTimeInterval(-900))
        let total = Int(try fixture.reports(start: day.start, end: day.end).totalMicroseconds / 1_000_000)
        launch()

        element("today-summary.total").click()
        let date = localDate(day.start)
        let removedBlock = element("day-overview.block.\(removed.id)@\(date)")
        waitUntil("Today's worklogs show as blocks") { removedBlock.exists }
        let removedTotal = element("day-overview.task-total.\(removedTask.id)")
        XCTAssertTrue(removedTotal.exists)
        removedBlock.click()
        let summary = element("day-overview.inspector.summary")
        waitUntil("Clicking a block shows its worklog") { summary.exists }
        XCTAssertTrue(summary.label.hasPrefix("\(removedTask.name), "), summary.label)
        XCTAssertFalse(removedTotal.exists, "The inspector replaces the totals.")

        element("day-overview.inspector.delete").click()
        let confirm = app.buttons["worklog-deletion.confirm"]
        XCTAssertTrue(confirm.waitForExistence(timeout: timeout))
        confirm.click()
        waitUntil("The deleted block leaves the timeline") { !removedBlock.exists }
        waitUntil("The totals return without the deleted task") {
            !summary.exists && self.element("day-overview.task-total.\(keptTask.id)").exists
        }
        XCTAssertFalse(removedTotal.exists)
        XCTAssertTrue(element("day-overview.block.\(kept.id)@\(date)").exists)
        let chip = element("day-overview.day.\(date)")
        let expected = spokenDuration(total - 600)
        waitUntil("Today's total drops by the deleted worklog") { chip.label.hasSuffix(", \(expected)") }
        XCTAssertTrue(try fixture.worklogs(removedTask).isEmpty)
        XCTAssertEqual(try fixture.worklogs(keptTask), [kept])
    }

    func testTheHistoryAndTheOverviewListTheWorklogActionsInOneOrder() throws {
        // The fixture, the overview and the test must share one local day.
        let day = try XCTUnwrap(Calendar.current.dateInterval(of: .day, for: Date()))
        try XCTSkipIf(
            Date().timeIntervalSince(day.start) < 1800 || day.end.timeIntervalSince(Date()) < 300,
            "The test doesn't run within 30 minutes after or 5 minutes before midnight.")
        let task = try fixture.create("Overview actions")
        let log = try completedToday(task, duration: 600)
        let titles = ["Edit times...", "Move to task...", "Split...", "Delete..."]
        launch()

        select(task)
        openWorklogMenu(log, until: titles[0])
        let historyItems = titles.map { app.menuItems[$0] }
        assertTopToBottom(historyItems, in: "The history's worklog menu")
        app.typeKey(.escape, modifierFlags: [])
        // A click while the menu closes would only dismiss it.
        waitUntil("The history's worklog menu closes") { !historyItems[0].exists }

        element("today-summary.total").click()
        let block = element("day-overview.block.\(log.id)@\(localDate(day.start))")
        waitUntil("Today's worklog shows as a block") { block.exists }
        block.rightClick()
        let blockItems = titles.map { app.menuItems[$0] }
        XCTAssertTrue(blockItems[0].waitForExistence(timeout: timeout))
        assertTopToBottom(blockItems, in: "The block's menu")
        app.typeKey(.escape, modifierFlags: [])
        waitUntil("The block's menu closes") { !blockItems[0].exists }

        block.click()
        let inspector = ["edit-times", "move", "split", "delete"].map { element("day-overview.inspector.\($0)") }
        waitUntil("Clicking the block shows its actions") { inspector[0].exists }
        assertTopToBottom(inspector, in: "The inspector")
    }

    func testTodayOpensAtItsLatestWorklogAndAgainAfterALaterOne() throws {
        // The fixture, the overview and the test must share one local day.
        let day = try XCTUnwrap(Calendar.current.dateInterval(of: .day, for: Date()))
        try XCTSkipIf(
            Date().timeIntervalSince(day.start) < 2700 || day.end.timeIntervalSince(Date()) < 300,
            "The test doesn't run within 45 minutes after or 5 minutes before midnight.")
        let task = try fixture.create("Overview opening")
        // The axis still reaches 18:00, so in the smallest window the day's first hour and its end don't fit together.
        let early = try fixture.completed(
            task, start: day.start.addingTimeInterval(600), end: day.start.addingTimeInterval(1200))
        launch()
        resizeWindow(to: CGSize(width: 760, height: 480))

        element("today-summary.total").click()
        let earlyBlock = element("day-overview.block.\(early.id)@\(localDate(day.start))")
        waitUntil("The early worklog shows as a block") { earlyBlock.exists }
        earlyBlock.rightClick()
        let edit = app.menuItems["Edit times..."]
        XCTAssertTrue(edit.waitForExistence(timeout: timeout), "The early block is in view.")
        app.typeKey(.escape, modifierFlags: [])
        waitUntil("The block's menu closes") { !edit.exists }

        select(task)
        let end = Date().addingTimeInterval(-60)
        // A gap of 3 hours or more folds, so worklogs in between keep the later one far down the timeline. Early in the
        // morning it is in view either way.
        var between = day.start.addingTimeInterval(1200 + 9000)
        while between.addingTimeInterval(600) <= end.addingTimeInterval(-600) {
            _ = try fixture.completed(task, start: between, end: between.addingTimeInterval(600))
            between += 600 + 9000
        }
        let late = try fixture.completed(task, start: end.addingTimeInterval(-600), end: end)
        element("today-summary.total").click()
        let lateBlock = element("day-overview.block.\(late.id)@\(localDate(day.start))")
        waitUntil("The overview opens at the later worklog") { self.isInView(lateBlock) }
    }

    func testAPastDayOpensAtItsFirstWorklogAndTheArrowKeysScrollToTheSelectedOne() throws {
        // The fixture, the overview and the test must share one local day.
        let calendar = Calendar.current
        let day = try XCTUnwrap(calendar.dateInterval(of: .day, for: Date()))
        try XCTSkipIf(
            day.end.timeIntervalSince(Date()) < 300, "The test doesn't run within 5 minutes before midnight.")
        func time(daysAgo: Int, hour: Int, minute: Int = 0) throws -> Date {
            let start = try XCTUnwrap(calendar.date(byAdding: .day, value: -daysAgo, to: day.start))
            return try XCTUnwrap(calendar.date(bySettingHour: hour, minute: minute, second: 0, of: start))
        }
        let task = try fixture.create("Overview scrolling")
        // The axis starts at 8:00, so the smallest window doesn't show this worklog from the top.
        let late = try fixture.completed(
            task, start: time(daysAgo: 2, hour: 22), end: time(daysAgo: 2, hour: 22, minute: 30))
        // Gaps under three hours don't fold, so the first and the last worklog don't fit the smallest window together.
        let long = try stride(from: 5, through: 23, by: 3).map { hour in
            try fixture.completed(
                task, start: time(daysAgo: 1, hour: hour), end: time(daysAgo: 1, hour: hour, minute: 30))
        }
        let first = try XCTUnwrap(long.first)
        let last = try XCTUnwrap(long.last)
        launch()
        resizeWindow(to: CGSize(width: 760, height: 480))

        func block(_ worklog: FixtureWorklog, daysAgo: Int) throws -> XCUIElement {
            element("day-overview.block.\(worklog.id)@\(localDate(try time(daysAgo: daysAgo, hour: 0)))")
        }
        element("today-summary.total").click()
        waitUntil("The overview shows") { self.element("day-overview.title").exists }

        app.typeKey("[", modifierFlags: .command)
        let firstBlock = try block(first, daysAgo: 1)
        let lastBlock = try block(last, daysAgo: 1)
        waitUntil("Yesterday opens at its first worklog") { self.isInView(firstBlock) }
        XCTAssertFalse(isInView(lastBlock), "The whole day doesn't fit the smallest window.")
        firstBlock.click()
        for _ in long.dropFirst() { app.typeKey(.downArrow, modifierFlags: []) }
        waitUntil("The down arrow scrolls to the last worklog") { self.isInView(lastBlock) }

        app.typeKey("[", modifierFlags: .command)
        let lateBlock = try block(late, daysAgo: 2)
        waitUntil("A day with only late work opens at that work") { self.isInView(lateBlock) }
    }

    func testEveryTaskTotalIsReachableAtTheMinimumWindowSize() throws {
        // The fixture, the overview and the test must share one local day.
        let day = try XCTUnwrap(Calendar.current.dateInterval(of: .day, for: Date()))
        try XCTSkipIf(
            Date().timeIntervalSince(day.start) < 3600 || day.end.timeIntervalSince(Date()) < 300,
            "The test doesn't run within an hour after or 5 minutes before midnight.")
        // Eight tasks, one after the other, each shorter than the one before, so the last total belongs to the last.
        var tasks: [FixtureTask] = []
        var end = Date().addingTimeInterval(-60)
        for index in 0..<8 {
            let task = try fixture.create("Overview task with a long name \(index + 1)")
            let start = end.addingTimeInterval(-Double(8 - index) * 60)
            _ = try fixture.completed(task, start: start, end: end)
            tasks.append(task)
            end = start
        }
        launch()
        resizeWindow(to: CGSize(width: 760, height: 480))

        element("today-summary.total").click()
        let row = element("day-overview.compact-totals")
        let last = element("day-overview.task-total.\(try XCTUnwrap(tasks.last).id)")
        waitUntil("The compact totals show every task") { row.exists && last.exists }
        // A point of slack for the frames' rounding.
        func lastIsInView() -> Bool { row.frame.insetBy(dx: -1, dy: -1).contains(last.frame) }
        XCTAssertFalse(lastIsInView(), "Eight totals don't fit the minimum window.")
        for _ in 0..<10 where !lastIsInView() {
            row.scroll(byDeltaX: -300, deltaY: 0)
        }
        XCTAssertTrue(lastIsInView(), "Scrolling the totals reaches the last one.")
        // The mark and the time take under 50 points, so the rest is the name.
        XCTAssertGreaterThan(last.frame.width, 80, "The line scrolls and doesn't cut the names down to a letter.")
        XCTAssertTrue(last.isHittable)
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

    func testCommandZeroGivesTheArrowKeysToTheOverviewAlsoAcrossADayWithoutWorklogs() throws {
        // The fixture, the overview and the test must share one local day.
        let day = try XCTUnwrap(Calendar.current.dateInterval(of: .day, for: Date()))
        try XCTSkipIf(
            Date().timeIntervalSince(day.start) < 1800 || day.end.timeIntervalSince(Date()) < 300,
            "The test doesn't run within 30 minutes after or 5 minutes before midnight.")
        let task = try fixture.create("Overview keyboard")
        _ = try fixture.create("Overview other task")
        _ = try completedToday(task, duration: 600)
        launch()
        // The click gives the sidebar the keyboard, where an arrow key would open the other task.
        select(task)

        app.typeKey("0", modifierFlags: .command)
        let timeline = element("day-overview.timeline")
        waitUntil("⌘0 shows today") { timeline.exists }
        app.typeKey(.downArrow, modifierFlags: [])
        let summary = element("day-overview.inspector.summary")
        waitUntil("The down arrow selects today's worklog") { summary.exists }

        app.typeKey("[", modifierFlags: .command)
        waitUntil("Yesterday has no worklogs") { self.element("day-overview.empty").exists }
        app.typeKey("]", modifierFlags: .command)
        waitUntil("⌘] steps back to today") { timeline.exists }
        XCTAssertFalse(summary.exists, "Another day clears the selection.")
        app.typeKey(.downArrow, modifierFlags: [])
        waitUntil("The down arrow still selects today's worklog") { summary.exists }
        app.typeKey(.escape, modifierFlags: [])
        waitUntil("Escape clears the selection") { !summary.exists }

        select(task)
        element("today-summary.total").click()
        waitUntil("The click shows the overview") { timeline.exists }
        app.typeKey("0", modifierFlags: .command)
        app.typeKey(.downArrow, modifierFlags: [])
        waitUntil("⌘0 takes the keyboard while the overview already shows") { summary.exists }

        app.typeKey("w", modifierFlags: .command)
        waitUntil("The window closes") { !self.trackerWindow.exists }
        showTrackerViaShortcut()
        waitUntil("⌘0 opens the window with the overview") { timeline.exists }
        app.typeKey(.downArrow, modifierFlags: [])
        waitUntil("The down arrow selects today's worklog in the new window") { summary.exists }
    }

    private func assertTopToBottom(_ items: [XCUIElement], in place: String, line: UInt = #line) {
        for (index, item) in items.enumerated() {
            XCTAssertTrue(item.exists, "\(place) misses action \(index + 1).", line: line)
        }
        let tops = items.map(\.frame.minY)
        XCTAssertTrue(
            zip(tops, tops.dropFirst()).allSatisfy { $0 < $1 },
            "\(place) doesn't list the actions top to bottom: \(tops).", line: line)
    }

    /// Whether the middle of a timeline block lies in the timeline's visible part.
    private func isInView(_ block: XCUIElement) -> Bool {
        block.exists
            && element("day-overview.timeline").frame.contains(CGPoint(x: block.frame.midX, y: block.frame.midY))
    }

    private func displayed(_ element: XCUIElement) -> String {
        guard element.exists else { return "" }
        // A static text's value is empty, not nil, so the label holds its text.
        if let value = element.value as? String, !value.isEmpty { return value }
        return element.label
    }

    /// The local date as the overview names its days, such as "2026-12-09". The overview's dates are Gregorian in any
    /// calendar the Mac uses.
    private func localDate(_ date: Date) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    /// The weekday as the app names it in the locale the tests launch with, such as "Monday".
    private func weekdayName(_ date: Date) -> String {
        date.formatted(Date.FormatStyle(locale: Self.appLocale).weekday(.wide))
    }
}
