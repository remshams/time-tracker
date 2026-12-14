import Foundation

/// The Quick Track step that picks when the chosen task started: Tab on a task opens it while a worklog runs, Return
/// switches.
struct QuickTrackSinceStep: Equatable, Sendable {
    let taskID: String
    /// The highlighted suggestion, used while `typed` is empty.
    var selected: Int?
    /// The time typed into the search field.
    var typed = ""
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
    public let typed: String
    /// The time Return switches at, or `nil` when there's none.
    public let chosen: Date?
    /// Why the typed time can't be used.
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

    @MainActor
    init?(
        _ step: QuickTrackSinceStep?, inputs: QuickTrackInputs, now: Date, calendar: Calendar,
        every interval: SwitchTimeStep = .fifteen
    ) {
        guard let step, let task = inputs.tasks.first(where: { $0.id == step.taskID }), let active = inputs.active,
            let runningStart = parseTimestamp(active.start)
        else { return nil }
        runningTaskID = active.taskId
        runningName = inputs.runningTaskName
        let rule = SwitchTimeRule(calendar: calendar, now: now, runningStart: runningStart, step: interval)
        self.task = task
        let options = rule.suggestions().map { date in
            QuickTrackSinceOption(
                date: date, time: clockText(date, calendar: calendar),
                ago: "\(Int(now.timeIntervalSince(date) / 60))m ago")
        }
        self.options = options
        typed = step.typed
        let isTyping = !step.typed.trimmingCharacters(in: .whitespaces).isEmpty
        let selected = isTyping ? nil : step.selected.flatMap { options.indices.contains($0) ? $0 : nil }
        self.selected = selected
        let chosen: Date?
        if isTyping {
            switch rule.parse(step.typed) {
            case .success(let date):
                chosen = date
                problem = nil
            case .failure(let failure):
                chosen = nil
                problem = Self.message(failure, runningName: inputs.runningTaskName, calendar: calendar)
            }
        } else {
            chosen = selected.map { options[$0].date }
            problem = options.isEmpty ? "\(inputs.runningTaskName) started less than 5 minutes ago." : nil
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

    private static func message(_ problem: SwitchTimeProblem, runningName: String, calendar: Calendar) -> String {
        switch problem {
        case .unreadable: "Type a time like 9:45, or -15 for 15 minutes ago."
        case .inFuture: "That time is still ahead."
        case .notAfterStart(let start):
            "\(runningName) started at \(clockText(start, calendar: calendar)). Pick a later time."
        }
    }
}
