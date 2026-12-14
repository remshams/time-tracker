import Foundation

/// Why a typed switch time can't be used.
public enum SwitchTimeProblem: Error, Equatable, Sendable {
    case unreadable
    case inFuture
    /// The time isn't after the running worklog's start, which is attached.
    case notAfterStart(Date)
}

/// The times a backdated switch can happen at: suggested times every `step` minutes and typed times.
///
/// A switch stops the running worklog at the chosen time, so the time must be after that worklog's start and not after
/// now. Only a running worklog can be switched this way: while nothing runs, the time since the last stop may belong to
/// another task's worklog, which the client can't see.
struct SwitchTimeRule {
    let calendar: Calendar
    let now: Date
    /// The running worklog's start.
    let runningStart: Date
    /// The minutes between suggestions. They sit on multiples of it within the hour, such as :00, :15, :30 and :45.
    var step = SwitchTimeStep.fifteen
    var limit = 5

    /// The newest marks every `step` minutes between the running worklog's start and now, oldest first, so they read
    /// like a timeline. When none fits, five-minute marks.
    func suggestions() -> [Date] {
        let found = marks(every: step.rawValue)
        return (found.isEmpty ? marks(every: SwitchTimeStep.five.rawValue) : found).reversed()
    }

    /// The suggestion to preselect: the newest full or half hour, because meetings start there, or the newest one.
    func preferredIndex(in suggestions: [Date]) -> Int? {
        guard !suggestions.isEmpty else { return nil }
        return suggestions.lastIndex { calendar.component(.minute, from: $0) % 30 == 0 } ?? suggestions.count - 1
    }

    /// Reads a typed time: `9:45`, `945`, `9.45` or `9` for today, or `-15` and `15m` for minutes ago.
    func parse(_ text: String) -> Result<Date, SwitchTimeProblem> {
        let trimmed = text.trimmingCharacters(in: .whitespaces).lowercased()
        let isRelative = trimmed.hasPrefix("-") || trimmed.hasSuffix("m")
        guard let date = isRelative ? relative(trimmed) : clockTime(trimmed) else { return .failure(.unreadable) }
        return check(date)
    }

    private func check(_ date: Date) -> Result<Date, SwitchTimeProblem> {
        if date > now { return .failure(.inFuture) }
        if date <= runningStart { return .failure(.notAfterStart(runningStart)) }
        return .success(date)
    }

    private func marks(every minutes: Int) -> [Date] {
        let floor = runningStart
        let components = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: now)
        guard let minute = components.minute,
            var mark = calendar.date(from: components)?.addingTimeInterval(-Double(minute % minutes * 60))
        else { return [] }
        var found: [Date] = []
        while mark > floor && found.count < limit {
            found.append(mark)
            mark = mark.addingTimeInterval(-Double(minutes * 60))
        }
        return found
    }

    private func relative(_ text: String) -> Date? {
        let digits = text.hasPrefix("-") ? text.dropFirst() : text.dropLast()
        guard let minutes = Int(digits), minutes > 0 else { return nil }
        return now.addingTimeInterval(-Double(minutes * 60))
    }

    private func clockTime(_ text: String) -> Date? {
        let parts = text.split(whereSeparator: { $0 == ":" || $0 == "." }).map(String.init)
        let hour: Int?
        let minute: Int?
        switch parts.count {
        case 2:
            hour = Int(parts[0])
            minute = parts[1].count == 2 ? Int(parts[1]) : nil
        case 1 where text.count <= 2:
            hour = Int(text)
            minute = 0
        case 1 where text.count <= 4:
            hour = Int(text.dropLast(2))
            minute = Int(text.suffix(2))
        default:
            return nil
        }
        guard let hour, let minute, (0..<24).contains(hour), (0..<60).contains(minute) else { return nil }
        return calendar.date(bySettingHour: hour, minute: minute, second: 0, of: now)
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
