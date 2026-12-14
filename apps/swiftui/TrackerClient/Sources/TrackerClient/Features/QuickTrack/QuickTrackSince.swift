import Foundation

/// The Quick Track step that picks when the chosen task started: Tab on a task opens it, Return switches.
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
    public let duration: DurationLineText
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
    /// The running worklog until the chosen time, or `nil` while nothing runs.
    public let stopped: QuickTrackSinceSegment?
    /// The chosen task from the chosen time until now.
    public let started: QuickTrackSinceSegment?

    @MainActor
    init?(_ step: QuickTrackSinceStep?, inputs: QuickTrackInputs, now: Date, calendar: Calendar) {
        guard let step, let task = inputs.tasks.first(where: { $0.id == step.taskID }) else { return nil }
        let runningStart = parseTimestamp(inputs.active?.start)
        let rule = SwitchTimeRule(calendar: calendar, now: now, runningStart: runningStart)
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
            stopped = nil
            started = nil
            return
        }
        let chosenText = clockText(chosen, calendar: calendar)
        if let active = inputs.active, let start = runningStart {
            let seconds = wholeSeconds(chosen.timeIntervalSince(start))
            stopped = QuickTrackSinceSegment(
                taskID: active.taskId, name: inputs.runningTaskName,
                span: "\(clockText(start, calendar: calendar))–\(chosenText)",
                duration: DurationLineText(seconds: seconds), seconds: seconds)
        } else {
            stopped = nil
        }
        let seconds = wholeSeconds(now.timeIntervalSince(chosen))
        started = QuickTrackSinceSegment(
            taskID: task.id, name: task.name, span: "\(chosenText)–now", duration: DurationLineText(seconds: seconds),
            seconds: seconds)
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
