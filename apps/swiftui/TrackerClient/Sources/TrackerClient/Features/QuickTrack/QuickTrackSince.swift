import Foundation

/// The Quick Track step that picks when the chosen task started, the time of a backdated switch (ADR 0057): Tab on a
/// task opens it while a worklog runs, Return switches as of the chosen time.
struct QuickTrackSinceStep: Equatable, Sendable {
    let taskID: String
    /// The worklog that ran when the step opened. The step shows only while it still runs.
    let runningWorklogID: String
    /// The end of the task's latest worklog, before which the core offers and accepts no time. `nil` for a task without
    /// worklogs, while the read that opening the step sends runs, and after it failed. After a failure the server
    /// refuses a time that overlaps (ADR 0048).
    var taskEnd: String?
    /// Whether the read of `taskEnd` still runs.
    var isReadingTaskEnd = true
    /// Whether Return waits for that read.
    var switchesAfterRead = false
    /// The suggestion the user chose, used while `typed` is blank. A chosen time that newer suggestions push out stays
    /// chosen. `nil` takes the first suggestion the core preselected for the step, which the store pins.
    var selected: Date?
    /// The time typed into the search field.
    var typed = ""

    /// The typed text, or `nil` while it is blank and the suggestions apply.
    var typedTime: String? { typed.trimmingCharacters(in: .whitespaces).isEmpty ? nil : typed }
}

/// The request for `tt_bridge_switch_times`.
struct SwitchTimesRequest: Codable, Equatable {
    let runningStart: String
    /// Names the running task in the problem messages.
    let runningTaskName: String
    /// Names the chosen task in the problem messages.
    let taskName: String
    /// The end of the chosen task's latest worklog, or `nil` when it has none or it isn't known.
    let taskEnd: String?
    let now: String
    /// An IANA time zone name, such as "Europe/Berlin".
    let timeZone: String
    /// 5, 10, 15 or 30.
    let intervalMinutes: Int
    let typed: String?
}

/// The Rust core's times for a backdated switch: suggestions and the instant a typed time names (ADR 0057).
struct SwitchTimes: Codable, Equatable {
    struct Suggestion: Codable, Equatable {
        let at: String
        /// Whole minutes before the request's `now`.
        let minutesAgo: Int
    }

    /// Oldest first.
    let suggestions: [Suggestion]
    /// The suggestion to highlight first, or `nil` without suggestions.
    let preselected: Int?
    /// The instant the typed time names, or `nil` without a usable typed time.
    let typedAt: String?
    /// The problem in English, such as "That time is still ahead."
    let message: String?

    static func ask(_ request: SwitchTimesRequest, rules: any WorklogRules) throws -> SwitchTimes {
        try askWorklogRules(rules.switchTimes, request)
    }
}

/// A suggested start time in the since step.
public struct QuickTrackSinceOption: Equatable, Sendable, Identifiable {
    public let date: Date
    /// The time, such as "16:30".
    public let time: String
    /// How long ago, such as "12m ago".
    public let ago: String
    public var id: Date { date }
}

/// One part of the since step's preview: the running worklog up to the chosen time, or the chosen task from it.
public struct QuickTrackSinceSegment: Equatable, Sendable {
    public let taskID: String
    public let name: String
    /// The span, such as "14:30–16:30" or "16:30–now".
    public let span: String
    /// The length in minutes, such as "1h 05m".
    public let duration: String
    /// The part's length, for drawing it to scale.
    public let seconds: Int
}

/// What the since step shows.
public struct QuickTrackSinceContent: Equatable, Sendable {
    public let task: TaskItem
    public let options: [QuickTrackSinceOption]
    /// The highlighted suggestion, or `nil` while a typed time replaces the suggestions.
    public let selected: Int?
    /// The time Return switches at, or `nil` when there's none.
    public let chosen: Date?
    /// Why there's no time to switch at.
    public let problem: String?
    /// The running task, which stops at the chosen time.
    public let runningTaskID: String
    public let runningName: String
    /// The chosen time, such as "16:30", or `nil` when there's none.
    public let chosenText: String?
    /// The running worklog until the chosen time.
    public let stopped: QuickTrackSinceSegment?
    /// The chosen task from the chosen time until now.
    public let started: QuickTrackSinceSegment?

    /// The step's content from the core's answer `times`, or `nil` while the step doesn't show or its task or the
    /// running worklog is gone.
    @MainActor
    init?(
        _ step: QuickTrackSinceStep?, inputs: QuickTrackInputs, times: Result<SwitchTimes, any Error>?, now: Date,
        calendar: Calendar
    ) {
        guard let step, let times, let task = inputs.tasks.first(where: { $0.id == step.taskID }),
            let active = inputs.active, let runningStart = parseTimestamp(active.start)
        else { return nil }
        self.task = task
        runningTaskID = active.taskId
        runningName = inputs.runningTaskName
        let answer: SwitchTimes
        switch times {
        case .success(let value): answer = value
        case .failure(let error):
            answer = SwitchTimes(
                suggestions: [], preselected: nil, typedAt: nil, message: error.localizedDescription)
        }
        let options = answer.suggestions.compactMap { suggestion in
            parseTimestamp(suggestion.at).map { date in
                QuickTrackSinceOption(
                    date: date, time: clockText(date, calendar: calendar), ago: "\(suggestion.minutesAgo)m ago")
            }
        }
        self.options = options
        problem = answer.message
        let chosen: Date?
        if step.typedTime != nil {
            selected = nil
            chosen = parseTimestamp(answer.typedAt)
        } else if let date = step.selected, date <= now {
            selected = options.firstIndex { $0.date == date }
            chosen = date
        } else {
            // Also a kept time the clock went back past: the switch never starts a worklog in the future.
            let selected = answer.preselected.flatMap { options.indices.contains($0) ? $0 : nil }
            self.selected = selected
            chosen = selected.map { options[$0].date }
        }
        self.chosen = chosen
        guard let chosen else {
            chosenText = nil
            stopped = nil
            started = nil
            return
        }
        let chosenText = clockText(chosen, calendar: calendar)
        self.chosenText = chosenText
        let before = wholeSeconds(chosen.timeIntervalSince(runningStart))
        stopped = QuickTrackSinceSegment(
            taskID: active.taskId, name: inputs.runningTaskName,
            span: "\(clockText(runningStart, calendar: calendar))–\(chosenText)", duration: minutesText(before),
            seconds: before)
        let after = wholeSeconds(now.timeIntervalSince(chosen))
        started = QuickTrackSinceSegment(
            taskID: task.id, name: task.name, span: "\(chosenText)–now", duration: minutesText(after), seconds: after)
    }
}

/// A duration in whole minutes, such as "12m" or "1h 05m".
func minutesText(_ seconds: Int) -> String {
    let minutes = max(0, seconds) / 60
    return minutes < 60 ? "\(minutes)m" : String(format: "%dh %02dm", minutes / 60, minutes % 60)
}

/// A local wall-clock time as `HH:mm`.
func clockText(_ date: Date, calendar: Calendar) -> String {
    let parts = calendar.dateComponents([.hour, .minute], from: date)
    return String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
}
