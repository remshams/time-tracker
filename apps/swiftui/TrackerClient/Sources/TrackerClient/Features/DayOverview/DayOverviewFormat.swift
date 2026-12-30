import Foundation

/// Names the overview's days, times and durations in the user's calendar, time zone and locale, for the window and
/// for VoiceOver.
public struct DayOverviewFormat {
    let calendar: Calendar
    let locale: Locale
    /// The loaded days, which hold a running worklog's seconds at the last read.
    let days: [DayOverviewDay]

    /// Formats in the calendar the overview loads its days with.
    public init(store: DayOverviewStore) {
        self.init(calendar: store.calendar, locale: .autoupdatingCurrent, days: store.days)
    }

    init(calendar: Calendar, locale: Locale, days: [DayOverviewDay] = []) {
        self.calendar = calendar
        self.locale = locale
        self.days = days
    }

    /// "Today", "Yesterday", or the weekday, such as "Wednesday". `days` are the overview's days, today last.
    public func title(of day: DayOverviewDay, in days: [DayOverviewDay]) -> String {
        switch daysAgo(day, in: days) {
        case 0: "Today"
        case 1: "Yesterday"
        default: format(day, style.weekday(.wide))
        }
    }

    /// The date under the title: with the weekday after "Today" and "Yesterday", such as "Friday, 13 November", and
    /// without it after a weekday, such as "11 November".
    public func subtitle(of day: DayOverviewDay, in days: [DayOverviewDay]) -> String {
        let date = style.day().month(.wide)
        return format(day, daysAgo(day, in: days) < 2 ? date.weekday(.wide) : date)
    }

    /// The weekday in a day strip chip, such as "Fri".
    public func weekday(of day: DayOverviewDay) -> String { format(day, style.weekday(.abbreviated)) }

    /// The day of the month in a day strip chip, such as "13".
    public func dayOfMonth(of day: DayOverviewDay) -> String { format(day, style.day()) }

    /// A day strip chip for VoiceOver, such as "Friday, 13 November, 5 hours, 51 minutes".
    public func spokenChip(_ day: DayOverviewDay, seconds: Int) -> String {
        let date = format(day, style.weekday(.wide).day().month(.wide))
        return "\(date), \(seconds > 0 ? spokenDuration(seconds) : "nothing tracked")"
    }

    /// The wall-clock hour on the timeline's axis, such as "9:00". Hour 24, the next midnight, reads as "0:00".
    public func hour(_ hour: Int) -> String {
        guard let midnight = date(of: "2001-01-01") else { return "\(hour)" }
        return time(midnight.addingTimeInterval(Double(hour % 24) * 3600))
    }

    /// A worklog part's times, such as "9:27 – 10:12" or "15:30 – now". A part that continues from the day before
    /// starts at the worklog's start, with its weekday; one that continues the next day ends at "next day".
    public func range(of segment: DayOverviewSegment, on day: DayOverviewDay) -> String {
        "\(start(of: segment, on: day)) – \(end(of: segment))"
    }

    /// A worklog part for VoiceOver: its task, project, times and duration, and whether it runs, continues or belongs
    /// to an archived task.
    public func spokenSegment(
        _ segment: DayOverviewSegment, on day: DayOverviewDay, projectName: String?, seconds: Int
    ) -> String {
        var parts = [
            segment.taskName, projectName, "\(start(of: segment, on: day)) to \(end(of: segment))",
            spokenDuration(seconds),
        ].compactMap(\.self)
        if segment.running { parts.append("running") }
        if segment.continuesBefore { parts.append("continues from the day before") }
        if segment.continuesAfter { parts.append("continues the next day") }
        if segment.taskArchived { parts.append("archived task") }
        return parts.joined(separator: ", ")
    }

    /// The whole worklog's times in the inspector, such as "13:57 – 14:51" or "15:30 – now". A time on another day
    /// than `day` names its weekday, such as "Wed 22:30 – 0:30".
    public func worklogRange(of segment: DayOverviewSegment, on day: DayOverviewDay) -> String {
        "\(worklogTime(segment.worklogStart, on: day)) – \(worklogEnd(of: segment, on: day))"
    }

    /// The selected worklog for VoiceOver: its task and project, its whole times and duration, and whether it runs or
    /// belongs to an archived task. A running worklog reads its seconds at the last read, so VoiceOver doesn't announce
    /// a new label every second.
    public func spokenWorklog(
        _ segment: DayOverviewSegment, on day: DayOverviewDay, projectName: String?
    ) -> String {
        var parts = [
            segment.taskName, projectName,
            "\(worklogTime(segment.worklogStart, on: day)) to \(worklogEnd(of: segment, on: day))",
            spokenDuration(DayOverviewDurations.atLastRead.worklogSeconds(of: segment, in: days)),
        ].compactMap(\.self)
        if segment.worklogEnd == nil { parts.append("running") }
        if segment.taskArchived { parts.append("archived task") }
        return parts.joined(separator: ", ")
    }

    /// When the day's first worklog started, such as "9:27", or "Wed 22:30" when it started the day before.
    public func firstStart(of day: DayOverviewDay) -> String {
        guard let first = day.segments.first else { return "–" }
        return start(of: first, on: day)
    }

    /// When the day's last worklog ended: its time, "Still running", or "Next day" for a worklog that continues.
    public func lastEnd(of day: DayOverviewDay) -> String {
        if day.segments.contains(where: \.running) { return "Still running" }
        if day.segments.contains(where: \.continuesAfter) { return "Next day" }
        return day.lastEnd.map(time(of:)) ?? "–"
    }

    /// A timestamp's wall-clock time, such as "16:42", or the timestamp as it came when it can't be read.
    public func time(of timestamp: String) -> String {
        parseTimestamp(timestamp).map(time) ?? timestamp
    }

    /// A gap's length as its mark shows it, such as "45 min untracked".
    public func gap(seconds: Int) -> String { "\(shortDuration(seconds)) untracked" }

    /// A gap for VoiceOver, such as "45 minutes untracked".
    public func spokenGap(seconds: Int) -> String { "\(spokenDuration(seconds)) untracked" }

    /// A duration in hours and minutes for untracked time, such as "45 min", "2 h" or "1 h 24 min".
    public func shortDuration(_ seconds: Int) -> String {
        let minutes = max(0, seconds) / 60
        guard minutes >= 60 else { return "\(minutes) min" }
        return minutes % 60 == 0 ? "\(minutes / 60) h" : "\(minutes / 60) h \(minutes % 60) min"
    }

    private func start(of segment: DayOverviewSegment, on day: DayOverviewDay) -> String {
        segment.continuesBefore ? worklogTime(segment.worklogStart, on: day) : time(of: segment.start)
    }

    private func end(of segment: DayOverviewSegment) -> String {
        if segment.running { return "now" }
        if segment.continuesAfter { return "next day" }
        return time(of: segment.end)
    }

    private func worklogEnd(of segment: DayOverviewSegment, on day: DayOverviewDay) -> String {
        segment.worklogEnd.map { worklogTime($0, on: day) } ?? "now"
    }

    /// A worklog's start or end: its time on `day`, with the weekday on another day.
    private func worklogTime(_ timestamp: String, on day: DayOverviewDay) -> String {
        guard let date = parseTimestamp(timestamp) else { return timestamp }
        guard let dayStart = self.date(of: day.date), !calendar.isDate(date, inSameDayAs: dayStart) else {
            return time(date)
        }
        return "\(date.formatted(style.weekday(.abbreviated))) \(time(date))"
    }

    private func daysAgo(_ day: DayOverviewDay, in days: [DayOverviewDay]) -> Int {
        guard let index = days.firstIndex(where: { $0.date == day.date }) else { return days.count }
        return days.count - 1 - index
    }

    private func time(_ date: Date) -> String {
        date.formatted(
            Date.FormatStyle(
                date: .omitted, time: .shortened, locale: locale, calendar: calendar,
                timeZone: calendar.timeZone))
    }

    /// A format with no fields yet in the user's calendar, time zone and locale.
    private var style: Date.FormatStyle {
        Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
    }

    private func format(_ day: DayOverviewDay, _ style: Date.FormatStyle) -> String {
        date(of: day.date)?.formatted(style) ?? day.date
    }

    /// The start of the Gregorian local date `value`, such as "2026-12-09", whatever calendar the user picked.
    private func date(of value: String) -> Date? {
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = calendar.timeZone
        let parts = value.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        return gregorian.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
    }
}

/// The overview's durations as text shows them. The running worklog's part ticks every second between two reads: it
/// lasts the worklog's elapsed seconds minus its offset, and the totals of the day, its task and its project gain what
/// it gained.
public struct DayOverviewDurations: Sendable {
    let runningWorklogID: String?
    let elapsedSeconds: Int?

    /// With `ticking`, reading this from a view body observes the running worklog and its elapsed seconds, so the view
    /// redraws each second while a worklog runs. Without it, it observes nothing, so a view that shows no running part
    /// doesn't redraw with the clock.
    public init(tracking: TrackingStore, ticking: Bool) {
        self =
            ticking
            ? DayOverviewDurations(runningWorklogID: tracking.active?.id, elapsedSeconds: tracking.elapsedSeconds)
            : .atLastRead
    }

    /// Durations that don't tick: each running part keeps the seconds of the last read.
    static let atLastRead = DayOverviewDurations(runningWorklogID: nil, elapsedSeconds: nil)

    init(runningWorklogID: String?, elapsedSeconds: Int?) {
        self.runningWorklogID = runningWorklogID
        self.elapsedSeconds = elapsedSeconds
    }

    /// The part's seconds. A running part of a worklog that tracking no longer runs, or whose elapsed time is
    /// unknown, keeps the seconds of the last read.
    public func seconds(of segment: DayOverviewSegment) -> Int {
        guard segment.running, segment.worklogId == runningWorklogID, let elapsedSeconds else { return segment.seconds }
        return max(0, elapsedSeconds - segment.offsetSeconds)
    }

    /// The whole worklog's seconds, which the inspector shows: from its start to its end, or its elapsed seconds while
    /// it runs. A running worklog that tracking no longer runs keeps its seconds at the last read, which its running
    /// part in `days` holds, also when `segment` is an earlier day's part.
    public func worklogSeconds(of segment: DayOverviewSegment, in days: [DayOverviewDay]) -> Int {
        if let start = parseTimestamp(segment.worklogStart), let end = parseTimestamp(segment.worklogEnd) {
            return wholeSeconds(end.timeIntervalSince(start))
        }
        if segment.worklogId == runningWorklogID, let elapsedSeconds { return elapsedSeconds }
        let latest =
            days.lazy.flatMap(\.segments).first { $0.worklogId == segment.worklogId && $0.running } ?? segment
        return latest.offsetSeconds + latest.seconds
    }

    public func totalSeconds(of day: DayOverviewDay) -> Int { day.totalSeconds + gained(day.segments) }

    public func trackedSeconds(of day: DayOverviewDay) -> Int { day.trackedSeconds + gained(day.segments) }

    public func seconds(of total: DayOverviewTaskTotal, on day: DayOverviewDay) -> Int {
        total.seconds + gained(day.segments.filter { $0.taskId == total.taskId })
    }

    public func seconds(of total: DayOverviewProjectTotal, on day: DayOverviewDay) -> Int {
        total.seconds + gained(day.segments.filter { $0.projectId == total.projectId })
    }

    private func gained(_ segments: [DayOverviewSegment]) -> Int {
        segments.reduce(0) { $0 + seconds(of: $1) - $1.seconds }
    }
}
