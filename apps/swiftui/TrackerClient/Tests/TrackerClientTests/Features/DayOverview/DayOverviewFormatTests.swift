import XCTest

@testable import TrackerClient

private let dates = ["2026-12-03", "2026-12-04", "2026-12-05", "2026-12-06", "2026-12-07", "2026-12-08", "2026-12-09"]

private func segment(
    _ start: String, _ end: String, worklogID: String = "w1", taskID: String = "t1", projectID: String? = nil,
    seconds: Int = 2700,
    offsetSeconds: Int = 0, continuesBefore: Bool = false, continuesAfter: Bool = false, running: Bool = false,
    archived: Bool = false, worklog: (start: String, end: String?)? = nil
) -> DayOverviewSegment {
    DayOverviewSegment(
        worklogId: worklogID, key: "\(worklogID)@2026-12-09", taskId: taskID, taskName: "Code review",
        taskArchived: archived, projectId: projectID, start: start, end: end, worklogStart: worklog?.start ?? start,
        worklogEnd: worklog.map(\.end) ?? (running ? nil : end), startHour: 9, endHour: 10, seconds: seconds,
        offsetSeconds: offsetSeconds, continuesBefore: continuesBefore, continuesAfter: continuesAfter,
        running: running)
}

private func day(
    _ date: String = "2026-12-09", segments: [DayOverviewSegment] = [], lastEnd: String? = nil,
    taskTotals: [DayOverviewTaskTotal] = [], projectTotals: [DayOverviewProjectTotal] = []
) -> DayOverviewDay {
    DayOverviewDay(
        date: date, totalSeconds: 5400, trackedSeconds: 5000, untrackedSeconds: 600, firstStart: segments.first?.start,
        lastEnd: lastEnd, axis: DayOverviewAxis(startHour: 8, endHour: 18), segments: segments, gaps: [],
        taskTotals: taskTotals, projectTotals: projectTotals)
}

private let week = dates.map { day($0) }

/// Times in Berlin, which is UTC+1 in December.
@MainActor private let format: DayOverviewFormat = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "Europe/Berlin")!
    return DayOverviewFormat(calendar: calendar, locale: Locale(identifier: "en_GB"))
}()

@MainActor
final class DayOverviewFormatTests: XCTestCase {
    func testTheTitleNamesTodayYesterdayOrTheWeekday() async {
        XCTAssertEqual(format.title(of: week[6], in: week), "Today")
        XCTAssertEqual(format.title(of: week[5], in: week), "Yesterday")
        XCTAssertEqual(format.title(of: week[4], in: week), "Monday")
        XCTAssertEqual(format.title(of: day("2026-11-30"), in: week), "Monday")
    }

    func testTheSubtitleAddsTheWeekdayOnlyAfterARelativeTitle() async {
        XCTAssertEqual(format.subtitle(of: week[6], in: week), "Wednesday 9 December")
        XCTAssertEqual(format.subtitle(of: week[5], in: week), "Tuesday 8 December")
        XCTAssertEqual(format.subtitle(of: week[4], in: week), "7 December")
    }

    func testAChipNamesItsWeekdayDayAndTotal() async {
        XCTAssertEqual(format.weekday(of: week[6]), "Wed")
        XCTAssertEqual(format.dayOfMonth(of: week[6]), "9")
        XCTAssertEqual(format.spokenChip(week[6], seconds: 3660), "Wednesday 9 December, 1 hour, 1 minute")
        XCTAssertEqual(format.spokenChip(week[6], seconds: 0), "Wednesday 9 December, nothing tracked")
    }

    func testAnUnreadableDateShowsAsItCame() async {
        XCTAssertEqual(format.weekday(of: day("someday")), "someday")
    }

    func testHoursReadOnTheClock() async {
        XCTAssertEqual(format.hour(9), "9:00")
        XCTAssertEqual(format.hour(18), "18:00")
        XCTAssertEqual(format.hour(24), "0:00")
    }

    func testARangeShowsTheTimesOfAFinishedPart() async {
        let part = segment("2026-12-09T08:27:00.000Z", "2026-12-09T09:12:00.000Z")

        XCTAssertEqual(format.range(of: part, on: week[6]), "9:27 – 10:12")
        XCTAssertEqual(
            format.spokenSegment(part, on: week[6], projectName: "Acme", seconds: 2700),
            "Code review, Acme, 9:27 to 10:12, 45 minutes")
    }

    func testARunningPartEndsNow() async {
        let part = segment("2026-12-09T14:30:00.000Z", "2026-12-09T15:42:00.000Z", running: true, archived: true)

        XCTAssertEqual(format.range(of: part, on: week[6]), "15:30 – now")
        XCTAssertEqual(
            format.spokenSegment(part, on: week[6], projectName: nil, seconds: 60),
            "Code review, 15:30 to now, 1 minute, running, archived task")
    }

    func testAPartAcrossMidnightNamesTheWorklogsStartOrTheNextDay() async {
        // The worklog started on Tuesday at 22:30 local time; its part on Wednesday starts at midnight.
        let morning = segment(
            "2026-12-08T23:00:00.000Z", "2026-12-08T23:40:00.000Z", offsetSeconds: 5400, continuesBefore: true,
            worklog: ("2026-12-08T21:30:00.000Z", "2026-12-08T23:40:00.000Z"))
        let evening = segment("2026-12-09T21:30:00.000Z", "2026-12-09T23:00:00.000Z", continuesAfter: true)

        XCTAssertEqual(format.range(of: morning, on: week[6]), "Tue 22:30 – 0:40")
        XCTAssertEqual(format.range(of: evening, on: week[6]), "22:30 – next day")
        XCTAssertEqual(
            format.spokenSegment(morning, on: week[6], projectName: nil, seconds: 2400),
            "Code review, Tue 22:30 to 0:40, 40 minutes, continues from the day before")
        XCTAssertEqual(
            format.spokenSegment(evening, on: week[6], projectName: nil, seconds: 5400),
            "Code review, 22:30 to next day, 1 hour, 30 minutes, continues the next day")
    }

    func testTheInspectorShowsTheWholeWorklogWithTheWeekdayOfATimeOnAnotherDay() async {
        // The worklog ran from Tuesday 22:30 to Thursday 0:40 local time; its part on Wednesday fills the day.
        let whole = segment(
            "2026-12-08T23:00:00.000Z", "2026-12-09T23:00:00.000Z", offsetSeconds: 5400, continuesBefore: true,
            continuesAfter: true, worklog: ("2026-12-08T21:30:00.000Z", "2026-12-09T23:40:00.000Z"))
        let finished = segment("2026-12-09T08:27:00.000Z", "2026-12-09T09:12:00.000Z")
        let running = segment(
            "2026-12-09T14:30:00.000Z", "2026-12-09T15:42:00.000Z", seconds: 60, running: true, archived: true)

        XCTAssertEqual(format.worklogRange(of: whole, on: week[6]), "Tue 22:30 – Thu 0:40")
        XCTAssertEqual(format.worklogRange(of: finished, on: week[6]), "9:27 – 10:12")
        XCTAssertEqual(format.worklogRange(of: running, on: week[6]), "15:30 – now")
        XCTAssertEqual(
            format.spokenWorklog(whole, on: week[6], projectName: "Acme"),
            "Code review, Acme, Tue 22:30 to Thu 0:40, 26 hours, 10 minutes")
        XCTAssertEqual(
            format.spokenWorklog(running, on: week[6], projectName: nil),
            "Code review, 15:30 to now, 1 minute, running, archived task")
        XCTAssertEqual(format.worklogRange(of: segment("start", "end"), on: week[6]), "start – end")
    }

    func testUnreadableTimesShowAsTheyCame() async {
        let part = segment("start", "end")

        XCTAssertEqual(format.range(of: part, on: week[6]), "start – end")
        XCTAssertEqual(format.time(of: "later"), "later")
        XCTAssertEqual(format.lastEnd(of: day(lastEnd: "later")), "later")
    }

    func testTheDayFactsNameTheFirstStartAndTheLastEnd() async {
        let finished = day(
            segments: [segment("2026-12-09T08:27:00.000Z", "2026-12-09T09:12:00.000Z")],
            lastEnd: "2026-12-09T17:05:00.000Z")
        let running = day(segments: [
            segment("2026-12-09T08:27:00.000Z", "2026-12-09T09:12:00.000Z"),
            segment("2026-12-09T14:30:00.000Z", "2026-12-09T15:42:00.000Z", running: true),
        ])
        let overnight = day(segments: [
            segment(
                "2026-12-08T23:00:00.000Z", "2026-12-08T23:40:00.000Z", offsetSeconds: 5400, continuesBefore: true,
                worklog: ("2026-12-08T21:30:00.000Z", "2026-12-08T23:40:00.000Z")),
            segment("2026-12-09T21:30:00.000Z", "2026-12-09T23:00:00.000Z", continuesAfter: true),
        ])

        XCTAssertEqual(format.firstStart(of: finished), "9:27")
        XCTAssertEqual(format.lastEnd(of: finished), "18:05")
        XCTAssertEqual(format.lastEnd(of: running), "Still running")
        XCTAssertEqual(format.firstStart(of: overnight), "Tue 22:30")
        XCTAssertEqual(format.lastEnd(of: overnight), "Next day")
        XCTAssertEqual(format.firstStart(of: day()), "–")
        XCTAssertEqual(format.lastEnd(of: day()), "–")
    }

    func testGapsReadInHoursAndMinutes() async {
        XCTAssertEqual(format.gap(seconds: 2700), "45 min untracked")
        XCTAssertEqual(format.spokenGap(seconds: 2700), "45 minutes untracked")
        XCTAssertEqual(format.shortDuration(59), "0 min")
        XCTAssertEqual(format.shortDuration(3599), "59 min")
        XCTAssertEqual(format.shortDuration(3600), "1 h")
        XCTAssertEqual(format.shortDuration(5040), "1 h 24 min")
        XCTAssertEqual(format.shortDuration(-60), "0 min")
    }
}

@MainActor
final class DayOverviewDurationsTests: XCTestCase {
    private let running = segment(
        "2026-12-09T14:30:00.000Z", "2026-12-09T15:42:00.000Z", worklogID: "w2", projectID: "p1", seconds: 600,
        offsetSeconds: 100,
        running: true)
    private let finished = segment("2026-12-09T08:27:00.000Z", "2026-12-09T09:12:00.000Z", taskID: "t2")

    private var today: DayOverviewDay {
        day(
            segments: [finished, running],
            taskTotals: [
                DayOverviewTaskTotal(
                    taskId: "t1", taskName: "Code review", taskArchived: false, projectId: "p1", seconds: 600),
                DayOverviewTaskTotal(
                    taskId: "t2", taskName: "Planning", taskArchived: false, projectId: nil, seconds: 2700),
            ],
            projectTotals: [
                DayOverviewProjectTotal(projectId: "p1", seconds: 600),
                DayOverviewProjectTotal(projectId: nil, seconds: 2700),
            ])
    }

    func testTheRunningPartTicksWithTheElapsedSeconds() async {
        let durations = DayOverviewDurations(runningWorklogID: "w2", elapsedSeconds: 760)

        XCTAssertEqual(durations.seconds(of: running), 660)
        XCTAssertEqual(durations.seconds(of: finished), 2700)
        XCTAssertEqual(durations.totalSeconds(of: today), 5460)
        XCTAssertEqual(durations.trackedSeconds(of: today), 5060)
        XCTAssertEqual(durations.seconds(of: today.taskTotals[0], on: today), 660)
        XCTAssertEqual(durations.seconds(of: today.taskTotals[1], on: today), 2700)
        XCTAssertEqual(today.projectTotals.map { durations.seconds(of: $0, on: today) }, [660, 2700])
    }

    func testOnlyTheTotalsOfTheRunningTaskAndItsProjectRun() async {
        XCTAssertEqual(today.taskTotals.map { today.isRunning($0) }, [true, false])
        XCTAssertEqual(today.projectTotals.map { today.isRunning($0) }, [true, false])
    }

    func testAPartKeepsItsReadSecondsWithoutTheElapsedTimeOfItsWorklog() async {
        for durations in [
            DayOverviewDurations(runningWorklogID: "w2", elapsedSeconds: nil),
            DayOverviewDurations(runningWorklogID: "w9", elapsedSeconds: 760),
            DayOverviewDurations(runningWorklogID: nil, elapsedSeconds: nil),
        ] {
            XCTAssertEqual(durations.seconds(of: running), 600)
            XCTAssertEqual(durations.totalSeconds(of: today), 5400)
        }
    }

    func testAFinishedPartOfTheRunningWorklogKeepsItsSeconds() async {
        let earlier = segment(
            "2026-12-08T22:00:00.000Z", "2026-12-08T23:00:00.000Z", worklogID: "w2", seconds: 3600,
            continuesAfter: true)

        XCTAssertEqual(DayOverviewDurations(runningWorklogID: "w2", elapsedSeconds: 9000).seconds(of: earlier), 3600)
    }

    func testTheInspectorCountsTheWholeWorklog() async {
        let overnight = segment(
            "2026-12-08T23:00:00.000Z", "2026-12-08T23:40:00.000Z", seconds: 2400, offsetSeconds: 5400,
            continuesBefore: true, worklog: ("2026-12-08T21:30:00.000Z", "2026-12-08T23:40:00.500Z"))
        let earlierPartOfRunning = segment(
            "2026-12-08T22:00:00.000Z", "2026-12-08T23:00:00.000Z", worklogID: "w2", seconds: 3600,
            continuesAfter: true, worklog: ("2026-12-08T22:00:00.000Z", nil))
        let ticking = DayOverviewDurations(runningWorklogID: "w2", elapsedSeconds: 9000)
        let stopped = DayOverviewDurations.atLastRead

        XCTAssertEqual(stopped.worklogSeconds(of: overnight, in: [today]), 7800)
        XCTAssertEqual(stopped.worklogSeconds(of: finished, in: [today]), 2700)
        XCTAssertEqual(ticking.worklogSeconds(of: earlierPartOfRunning, in: [today]), 9000)
        XCTAssertEqual(ticking.worklogSeconds(of: running, in: [today]), 9000)
        XCTAssertEqual(
            stopped.worklogSeconds(of: running, in: [today]), 700,
            "A stopped worklog keeps the seconds of the last read.")
    }

    func testAnEarlierPartOfARunningWorklogCountsTheWholeWorklogAtTheLastRead() async {
        // The worklog started the day before; its part on that day ends at midnight, but it ran on into today.
        let earlierPart = segment(
            "2026-12-08T22:00:00.000Z", "2026-12-08T23:00:00.000Z", worklogID: "w2", seconds: 3600,
            continuesAfter: true, worklog: ("2026-12-08T22:00:00.000Z", nil))
        let earlierDay = day("2026-12-08", segments: [earlierPart])
        let stopped = DayOverviewDurations.atLastRead

        XCTAssertEqual(stopped.worklogSeconds(of: earlierPart, in: [earlierDay, today]), 700)
        XCTAssertEqual(
            stopped.worklogSeconds(of: earlierPart, in: []), 3600,
            "Without the running part, its own part is all it has.")
        XCTAssertEqual(
            DayOverviewFormat(calendar: format.calendar, locale: format.locale, days: [earlierDay, today])
                .spokenWorklog(earlierPart, on: today, projectName: nil),
            "Code review, Tue 23:00 to now, 11 minutes, running")
    }

    func testTheRunningPartNeverGoesBelowZero() async {
        XCTAssertEqual(DayOverviewDurations(runningWorklogID: "w2", elapsedSeconds: 50).seconds(of: running), 0)
    }
}
