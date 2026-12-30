import AppKit
import TrackerClient

struct MenuValueField {
    let item: NSMenuItem
    let label: NSTextField
    let titleLabel: NSTextField
    let title: String

    func update(_ value: DurationLineText, help: String? = nil) {
        if label.stringValue != value.text { show(value) }
        if let help, label.toolTip != help { label.toolTip = help }
        if let help, titleLabel.toolTip != help { titleLabel.toolTip = help }
    }

    /// Shows the duration with its seconds dimmed. VoiceOver reads its spoken form.
    func show(_ value: DurationLineText) {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = label.alignment
        paragraph.lineBreakMode = label.lineBreakMode
        let text = NSMutableAttributedString(
            string: value.text,
            attributes: [
                .font: label.font ?? NSFont.menuFont(ofSize: 0), .foregroundColor: NSColor.labelColor,
                .paragraphStyle: paragraph,
            ])
        text.dimSeconds(of: value, endingAt: text.length)
        label.attributedStringValue = text
        item.title = "\(title), \(value.text)"
        label.setAccessibilityLabel(value.spoken)
        item.setAccessibilityLabel("\(title), \(value.spoken)")
    }
}

struct MenuTaskRow {
    /// The most a name takes, in points. macOS made a menu at most 1152 points wide on a screen of 1920, so a row with
    /// its time also fits on a small laptop.
    private static let nameLimit = 480.0

    let item: NSMenuItem
    let entry: TrackerMenuTask
    let name: MenuTaskName
    let isStale: Bool

    var reservedWidth: CGFloat {
        let widest = DurationLineText(placeholder: "000000:00:00")
        return styledTitle(Self.title(entry, name: name.text, duration: widest.text), duration: widest).size().width
            + 70
    }

    func update(duration: DurationLineText, help: String) {
        let nextTitle = Self.title(entry, name: name.text, duration: duration.text)
        if item.title != nextTitle {
            item.title = nextTitle
            setDurationFont(duration)
            // The open menu drops the project below a changed title until it is set again.
            item.subtitle = nil
            item.subtitle = entry.projectName
            item.setAccessibilityLabel(Self.spokenLabel(entry, duration: duration, isStale: isStale))
        }
        let toolTip = name.toolTip(help)
        if item.representedObject != nil, item.toolTip != toolTip { item.toolTip = toolTip }
    }

    func setDurationFont(_ duration: DurationLineText) {
        item.attributedTitle = styledTitle(item.title, duration: duration)
    }

    /// The font of the row's name, which is bold while the task runs.
    static func font(of entry: TrackerMenuTask, isStale: Bool) -> NSFont {
        let menuFont = NSFont.menuFont(ofSize: 0)
        return entry.isRunning && !isStale ? NSFont.boldSystemFont(ofSize: menuFont.pointSize) : menuFont
    }

    /// The task's name as a row in the menu shows it.
    static func name(of entry: TrackerMenuTask, isStale: Bool) -> MenuTaskName {
        let font = font(of: entry, isStale: isStale)
        return MenuTaskName(entry.task.name, limit: nameLimit) {
            NSAttributedString(string: $0, attributes: [.font: font]).size().width
        }
    }

    /// The row's title. `name` and `duration` are the shown or the spoken ones.
    static func title(_ entry: TrackerMenuTask, name: String, duration: String) -> String {
        let archived = entry.task.archived ? "  Archived" : ""
        return "\(name)  \(duration)\(archived)"
    }

    /// What VoiceOver reads for the row, such as "Review  45 minutes, project Acme, not tracking".
    static func spokenLabel(_ entry: TrackerMenuTask, duration: DurationLineText?, isStale: Bool) -> String {
        let title = duration.map { Self.title(entry, name: entry.task.name, duration: $0.spoken) } ?? entry.task.name
        let status = accessibilityStatus(isRunning: entry.isRunning, isStale: isStale)
        return [title, entry.projectName.map { "project \($0)" }, status].compactMap(\.self).joined(separator: ", ")
    }

    private static func accessibilityStatus(isRunning: Bool, isStale: Bool) -> String {
        switch (isStale, isRunning) {
        case (true, true): return "last confirmed tracking, current status unavailable"
        case (true, false): return "current tracking status unavailable"
        case (false, true): return "tracking"
        case (false, false): return "not tracking"
        }
    }

    private func styledTitle(_ title: String, duration: DurationLineText) -> NSAttributedString {
        let running = entry.isRunning && !isStale
        let font = Self.font(of: entry, isStale: isStale)
        let text = NSMutableAttributedString(string: title, attributes: [.font: font])
        let range = (title as NSString).range(of: duration.text, options: .backwards)
        text.addAttribute(
            .font,
            value: NSFont.monospacedDigitSystemFont(
                ofSize: font.pointSize, weight: running ? .bold : .regular), range: range)
        text.dimSeconds(of: duration, endingAt: NSMaxRange(range))
        return text
    }
}

extension NSMutableAttributedString {
    /// Dims the seconds of `duration`, whose text ends at `end`, as the main window does.
    func dimSeconds(of duration: DurationLineText, endingAt end: Int) {
        let length = (duration.seconds as NSString).length
        guard length > 0 else { return }
        addAttribute(
            .foregroundColor, value: NSColor.secondaryLabelColor, range: NSRange(location: end - length, length: length)
        )
    }
}
