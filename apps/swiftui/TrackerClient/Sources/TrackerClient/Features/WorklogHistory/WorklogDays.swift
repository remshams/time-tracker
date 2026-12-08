import Foundation

/// The selected task's loaded worklogs by local day, newest day first, with one hour axis for all days so that bars
/// line up from one day to the next.
///
/// The Rust core splits the worklogs at midnight, sums the days and fits the axis (ADR 0049); this type names the days
/// and times for the window and lets the running row tick between two groupings. Today's total comes from the daily
/// totals while they are available, so it matches the sidebar and the task header.
public struct WorklogDays: Equatable, Sendable {
    public let days: [WorklogDay]
    public let axis: WorklogHourAxis
    /// Why the worklogs couldn't be grouped, or `nil`.
    public let failure: String?

    /// Names the days and rows of `grouping`. The running row of the worklog `runningWorklogID` lasts `elapsedSeconds`
    /// minus its offset from the worklog's start, or has no duration while the elapsed time is unknown. A running row of
    /// another worklog, which tracking has left while the history still reloads, keeps its grouped length.
    /// `todaySeconds` is today's total from the daily totals, or `nil` while they are unavailable.
    init(
        grouping: WorklogDayGrouping, worklogs: [WorklogItem], runningWorklogID: String?, elapsedSeconds: Int?,
        todaySeconds: Int?, today: Date, calendar: Calendar, locale: Locale = .autoupdatingCurrent
    ) {
        let format = WorklogDayFormat(today: today, calendar: calendar, locale: locale)
        let byID = Dictionary(worklogs.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        days = grouping.days.map { day in
            let rows = day.segments.compactMap { segment in
                byID[segment.worklogId].flatMap {
                    WorklogDayRow(
                        segment: segment, date: day.date, worklog: $0, isTracked: $0.id == runningWorklogID,
                        elapsedSeconds: elapsedSeconds, format: format)
                }
            }
            // The running row's live seconds replace the seconds it had when the day was grouped.
            let grouped = day.segments.filter(\.running).reduce(0) { $0 + $1.seconds }
            let live = rows.filter(\.isRunning).reduce(0) { $0 + ($1.seconds ?? 0) }
            let total = day.totalSeconds.map { $0 - grouped + live }
            return WorklogDay(
                id: day.date, title: format.title(date: day.date, daysAgo: day.daysAgo),
                totalSeconds: day.daysAgo == 0 ? todaySeconds ?? total : total, rows: rows)
        }
        axis = WorklogHourAxis(startHour: grouping.axis.startHour, endHour: grouping.axis.endHour)
        failure = nil
    }

    /// No days, with the reason they couldn't be grouped.
    init(failure: String) {
        days = []
        axis = WorklogHourAxis(startHour: 9, endHour: 17)
        self.failure = failure
    }
}

extension WorklogDays {
    /// The selected task's days as the history panel shows them. Reading this from a view body observes the loaded
    /// worklogs, the running worklog's elapsed seconds, the current day and the task's daily total, so the view redraws
    /// when any of them changes. The history store asks the Rust core again only when the worklogs, the minute or the
    /// time zone changed.
    public init(
        history: WorklogHistoryStore, tracking: TrackingStore, dailyTotals: DailyTotalsStore, taskID: String
    ) {
        let isRunning = tracking.active?.taskId == taskID
        let calendar = dailyTotals.calendar
        switch history.dayGrouping(runningEnd: tracking.runningEnd, timeZone: calendar.timeZone) {
        case .success(let grouping):
            self.init(
                grouping: grouping, worklogs: history.worklogs, runningWorklogID: tracking.active?.id,
                elapsedSeconds: tracking.elapsedSeconds,
                todaySeconds: dailyTotals.taskTotal(taskID: taskID).content?.shownSeconds(isRunning: isRunning),
                today: dailyTotals.today(), calendar: calendar)
        case .failure(let failure):
            self.init(failure: failure.localizedDescription)
        }
    }
}

/// One local day of the history: its title, its total and its rows, newest first.
public struct WorklogDay: Identifiable, Equatable, Sendable {
    /// The local date, such as "2026-11-18".
    public let id: String
    /// "Today", "Yesterday", or the weekday and date, such as "Tue 17 Nov".
    public let title: String
    /// The day's total in whole seconds, or `nil` for the oldest loaded day while older worklogs are unloaded.
    public let totalSeconds: Int?
    public let rows: [WorklogDayRow]

    /// The day's total as the window shows it, or `nil` when it is hidden.
    public var total: DurationText? { totalSeconds.map(DurationText.init(seconds:)) }

    /// The day header for VoiceOver, such as "Today, 1 hour, 4 minutes".
    public var accessibilityLabel: String {
        totalSeconds.map { "\(title), \(spokenDuration($0))" } ?? title
    }
}

/// One worklog's part on one day.
public struct WorklogDayRow: Identifiable, Equatable, Sendable {
    /// The worklog's ID on the part where it starts, so that UI tests find a worklog by its ID. Later parts of a
    /// worklog that crosses midnight add their local date, such as "w1.2026-11-18", so that every row has its own ID.
    public let id: String
    public let worklog: WorklogItem
    /// The worklog's whole range, such as "09:12 – 10:40" or "23:10 – now", on every part of the worklog.
    public let range: String
    /// The part's duration in whole seconds, or `nil` for a running worklog whose elapsed time is unknown.
    public let seconds: Int?
    /// Whether this part ends now. Earlier parts of a running worklog have ended at midnight.
    public let isRunning: Bool
    /// Where the part starts and ends on its day, in wall-clock hours from 0 to 24.
    public let startHour: Double
    public let endHour: Double
    /// The row for VoiceOver, such as "09:12 to 10:40, 1 hour, 28 minutes".
    public let accessibilityLabel: String

    /// The part's duration as the window shows it, or `nil` while it is unknown.
    public var duration: DurationText? { seconds.map(DurationText.init(seconds:)) }

    /// A row for `segment` on the local date `date`, or `nil` when the worklog's start can't be read. The running part
    /// lasts `elapsedSeconds` minus its offset, and its bar grows by the seconds it gained since the grouping. A running
    /// part of a worklog that tracking no longer runs, `isTracked` false, keeps its grouped length.
    fileprivate init?(
        segment: WorklogDayGrouping.Segment, date: String, worklog: WorklogItem, isTracked: Bool,
        elapsedSeconds: Int?, format: WorklogDayFormat
    ) {
        guard let worklogStart = parseTimestamp(worklog.start) else { return nil }
        id = segment.continuesBefore ? "\(worklog.id).\(date)" : worklog.id
        self.worklog = worklog
        let start = format.time(worklogStart)
        // An end before the start is a moment at the start, as the grouping shows it.
        let end =
            worklog.end == nil ? "now" : format.time(max(worklogStart, parseTimestamp(worklog.end) ?? worklogStart))
        range = "\(start) – \(end)"
        isRunning = segment.running
        startHour = segment.startHour
        if isRunning, isTracked {
            let live = elapsedSeconds.map { max(0, $0 - segment.offsetSeconds) }
            seconds = live
            endHour =
                live.map { min(24, max(segment.startHour, segment.endHour + Double($0 - segment.seconds) / 3600)) }
                ?? segment.startHour
        } else {
            seconds = segment.seconds
            endHour = segment.endHour
        }
        var label = "\(start) to \(end)"
        if let seconds { label += ", \(spokenDuration(seconds))" }
        if isRunning { label += ", running" }
        accessibilityLabel = label
    }
}

/// Names days and times in the user's calendar, time zone and locale.
struct WorklogDayFormat {
    let today: Date
    let calendar: Calendar
    let locale: Locale

    init(today: Date, calendar: Calendar, locale: Locale) {
        self.today = calendar.startOfDay(for: today)
        self.calendar = calendar
        self.locale = locale
    }

    /// "Today", "Yesterday", or the weekday and date of `date`, a Gregorian local date such as "2026-11-18", in the
    /// user's calendar, with the year when it isn't the current one.
    func title(date: String, daysAgo: Int) -> String {
        switch daysAgo {
        case 0: return "Today"
        case 1: return "Yesterday"
        default:
            // The Rust core's dates are Gregorian, whatever calendar the user picked.
            var gregorian = Calendar(identifier: .gregorian)
            gregorian.timeZone = calendar.timeZone
            let parts = date.split(separator: "-").compactMap { Int($0) }
            guard parts.count == 3,
                let day = gregorian.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
            else { return date }
            var style = self.style.weekday(.abbreviated).day().month(.abbreviated)
            if calendar.component(.year, from: day) != calendar.component(.year, from: today) {
                style = style.year()
            }
            return day.formatted(style)
        }
    }

    /// A format with no fields yet in the user's calendar, time zone and locale.
    var style: Date.FormatStyle {
        Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
    }

    func time(_ date: Date) -> String {
        date.formatted(
            Date.FormatStyle(
                date: .omitted, time: .shortened, locale: locale, calendar: calendar,
                timeZone: calendar.timeZone))
    }

    /// The wall-clock hours of `date` on `day`, so that a day with a daylight saving change keeps its bars at their
    /// clock times. A date on the next day is 24.
    func hours(_ date: Date, day: Date) -> Double {
        guard calendar.isDate(date, inSameDayAs: day) else { return date > day ? 24 : 0 }
        let parts = calendar.dateComponents([.hour, .minute, .second, .nanosecond], from: date)
        let seconds = Double(parts.second ?? 0) + Double(parts.nanosecond ?? 0) / 1_000_000_000
        return Double(parts.hour ?? 0) + Double(parts.minute ?? 0) / 60 + seconds / 3600
    }
}
