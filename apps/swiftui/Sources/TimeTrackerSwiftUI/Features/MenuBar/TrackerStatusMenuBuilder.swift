import AppKit
import TrackerClient

/// A command a menu item runs, with the connection the menu showed when it opened.
struct TrackerMenuCommand {
    enum Action {
        case start(String), stop(String), copy(TaskCopyAction, String), openWindow, quit
    }

    let action: Action
    let connection: ConnectionSettings
}

/// The status item's open menu and the live value fields and task rows the controller updates while it is open.
struct TrackerStatusMenu {
    let menu: NSMenu
    let elapsedField: MenuValueField?
    let totalField: MenuValueField?
    let projectFields: [MenuValueField]
    let taskRows: [String: MenuTaskRow]
}

/// Lays out the status item's `NSMenu` from the menu content. Every command item calls `itemAction` on `target`
/// with a `TrackerMenuCommand` as its represented object.
struct TrackerStatusMenuBuilder {
    let menuBar: MenuBarStore
    let connection: ConnectionSettings
    let target: AnyObject
    let itemAction: Selector

    func makeMenu(_ content: TrackerMenuContent, appearance: NSAppearance) -> TrackerStatusMenu {
        let menu = NSMenu()
        menu.appearance = appearance
        menu.autoenablesItems = false
        let elapsedField = addStatus(content, to: menu)
        menu.addItem(.separator())
        addText(content.dailyTotalsStatus == .cached ? "Today, cached" : "Today", to: menu)
        let totalField = addText(
            "Total", value: content.totalText.text, to: menu,
            help: content.totalsExplanation, liveValue: true)
        totalField?.show(content.totalText)
        let projectFields = content.projects.compactMap { project in
            let field = addText(
                project.name, value: project.durationText.text, to: menu, liveValue: true, isPartOfTotal: true)
            field?.show(project.durationText)
            return field
        }
        menu.addItem(.separator())
        let taskRows = addTodayTasks(content, appearance: appearance, to: menu)
        addOtherTasks(content, appearance: appearance, to: menu)
        menu.addItem(.separator())
        addAction("Open Time Tracker", action: .openWindow, to: menu)
        addAction("Quit Time Tracker", action: .quit, to: menu)
        return TrackerStatusMenu(
            menu: menu, elapsedField: elapsedField, totalField: totalField, projectFields: projectFields,
            taskRows: taskRows)
    }

    /// The connection, the running task and any problems. Returns the running task's elapsed time field.
    private func addStatus(_ content: TrackerMenuContent, to menu: NSMenu) -> MenuValueField? {
        let serverURL =
            connection.mode == .server
            ? connection.serverURL.trimmingCharacters(in: .whitespacesAndNewlines) : nil
        addText(content.connectionStatusText, value: serverURL, to: menu)
        if content.showsLastConfirmedState { addText("Showing last confirmed state", to: menu) }
        let elapsedField = addText(
            content.runningTaskName, project: content.runningProjectName, value: content.elapsedText?.text, to: menu,
            liveValue: true)
        if let elapsed = content.elapsedText { elapsedField?.show(elapsed) }
        if let status = content.autoPauseStatusText { addText(status, to: menu) }
        if let error = content.trackingError { addText(error, to: menu) }
        return elapsedField
    }

    /// A row for each task tracked today, or a text that says why there is none.
    private func addTodayTasks(
        _ content: TrackerMenuContent, appearance: NSAppearance, to menu: NSMenu
    ) -> [String: MenuTaskRow] {
        var taskRows: [String: MenuTaskRow] = [:]
        for entry in content.todayTasks {
            let name = MenuTaskRow.name(of: entry, isStale: content.isStale)
            let item = addTask(
                entry, name: name, duration: entry.durationText, help: content.totalsExplanation, content: content,
                appearance: appearance, to: menu)
            let row = MenuTaskRow(item: item, entry: entry, name: name, isStale: content.isStale)
            taskRows[entry.id] = row
            row.setDurationFont(entry.durationText)
            menu.minimumWidth = max(menu.minimumWidth, row.reservedWidth)
        }
        if content.todayTasks.isEmpty {
            let empty: String
            switch content.dailyTotalsStatus {
            case .current: empty = "No time logged today"
            case .cached: empty = "Last confirmed totals are empty"
            case .loading: empty = "Loading today's totals"
            case .unavailable: empty = "Today's totals are unavailable"
            }
            addText(empty, to: menu)
        }
        return taskRows
    }

    /// The submenu that starts a task without time today.
    private func addOtherTasks(_ content: TrackerMenuContent, appearance: NSAppearance, to menu: NSMenu) {
        guard !content.otherTasks.isEmpty else { return }
        let submenu = NSMenu(title: "Start tracking")
        submenu.appearance = appearance
        submenu.autoenablesItems = false
        for entry in content.otherTasks {
            let name = MenuTaskRow.name(of: entry, isStale: content.isStale)
            addTask(entry, name: name, duration: nil, help: nil, content: content, appearance: appearance, to: submenu)
        }
        let parent = NSMenuItem(title: "Start tracking", action: nil, keyEquivalent: "")
        parent.submenu = submenu
        parent.isEnabled = true
        menu.addItem(parent)
    }

    @discardableResult
    private func addTask(
        _ entry: TrackerMenuTask, name: MenuTaskName, duration: DurationLineText?, help: String?,
        content: TrackerMenuContent, appearance: NSAppearance, to menu: NSMenu
    ) -> NSMenuItem {
        let isRunning = entry.isRunning && !content.isStale
        let title = duration.map { MenuTaskRow.title(entry, name: name.text, duration: $0.text) } ?? name.text
        let trackingAction = entry.trackingAction(in: content).map { action -> TrackerMenuCommand.Action in
            switch action {
            case .start(let taskID): return .start(taskID)
            case .stop(let worklogID): return .stop(worklogID)
            }
        }
        let submenu = NSMenu(title: entry.task.name)
        submenu.appearance = appearance
        submenu.autoenablesItems = false
        addAction(
            entry.isRunning ? "Stop tracking" : "Start tracking",
            action: trackingAction, enabled: trackingAction != nil, to: submenu)
        submenu.addItem(.separator())
        for action in TaskCopyAction.allCases {
            let available =
                menuBar.menuCopyValue(
                    action, taskID: entry.id,
                    connection: connection) != nil
            let item = addAction(action.title, action: .copy(action, entry.id), enabled: available, to: submenu)
            item.setAccessibilityIdentifier("menu.copy.\(entry.id).\(action.rawValue)")
        }
        let item = addAction(title, action: trackingAction, to: menu)
        item.setAccessibilityIdentifier("menu.task.\(entry.id)")
        item.setAccessibilityValue("Task color: \(TaskColor.forTaskID(entry.id).name)")
        item.submenu = submenu
        if trackingAction != nil {
            // Setting a submenu assigns submenuAction; restore the row's tracking action afterward.
            item.target = target
            item.action = itemAction
        }
        if isRunning {
            item.attributedTitle = NSAttributedString(
                string: title,
                attributes: [.font: MenuTaskRow.font(of: entry, isStale: content.isStale)])
        }
        item.image = TaskDotImage.make(
            color: TaskColor.forTaskID(entry.id),
            isRunning: isRunning, appearance: appearance)
        item.preferredImageVisibility = .visible
        item.toolTip =
            name.toolTip(
                trackingAction != nil
                    ? help : "Open the submenu to copy this task's name or time. Tracking is unavailable.")
        item.subtitle = entry.projectName
        item.setAccessibilityLabel(MenuTaskRow.spokenLabel(entry, duration: duration, isStale: content.isStale))
        return item
    }

    /// Adds a row that can't be clicked. `project` follows the title dimmed. A part of the total is
    /// indented and its name dimmed.
    @discardableResult
    private func addText(
        _ name: String, project: String? = nil, value: String? = nil, to menu: NSMenu,
        help: String? = nil, liveValue: Bool = false, isPartOfTotal: Bool = false
    ) -> MenuValueField? {
        let title = project.map { "\(name)  \($0)" } ?? name
        let spokenTitle = project.map { "\(name), project \($0)" } ?? name
        let text = value.map { "\(spokenTitle), \($0)" } ?? spokenTitle
        let item = NSMenuItem(title: text, action: nil, keyEquivalent: "")
        item.isEnabled = false
        let label = NSTextField(labelWithString: title)
        label.font = .menuFont(ofSize: 0)
        label.textColor = isPartOfTotal ? .secondaryLabelColor : .labelColor
        if let project { label.attributedStringValue = Self.dimmed(project, endOf: title) }
        label.lineBreakMode = .byTruncatingMiddle
        label.toolTip = help ?? title
        label.setAccessibilityLabel(spokenTitle)
        let valueLabel = value.map { NSTextField(labelWithString: $0) }
        valueLabel?.font =
            liveValue
            ? NSFont.monospacedDigitSystemFont(
                ofSize: NSFont.menuFont(ofSize: 0).pointSize,
                weight: .regular) : label.font
        valueLabel?.textColor = .labelColor
        valueLabel?.alignment = .right
        valueLabel?.lineBreakMode = .byTruncatingMiddle
        valueLabel?.toolTip = help ?? value
        valueLabel?.setAccessibilityLabel(value ?? "")
        let valueSize = valueLabel?.fittingSize ?? .zero
        let valueWidth =
            liveValue && valueLabel != nil
            ? max(
                valueSize.width,
                NSAttributedString(
                    string: "~000000:00:00",
                    attributes: [
                        .font: valueLabel?.font ?? NSFont.menuFont(ofSize: 0)
                    ]
                ).size().width) : valueSize.width
        let width = min(480, label.fittingSize.width + valueWidth + (value == nil ? 40 : 56) + (isPartOfTotal ? 12 : 0))
        let height = max(label.fittingSize.height, valueSize.height) + 8
        let view = NSView(frame: NSRect(x: 0, y: 0, width: width, height: height))
        view.appearance = menu.appearance
        view.autoresizingMask = [.width]
        label.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: isPartOfTotal ? 32 : 20),
            label.centerYAnchor.constraint(equalTo: view.centerYAnchor),
        ])
        if let valueLabel {
            valueLabel.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(valueLabel)
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            NSLayoutConstraint.activate([
                valueLabel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -20),
                valueLabel.centerYAnchor.constraint(equalTo: view.centerYAnchor),
                label.trailingAnchor.constraint(lessThanOrEqualTo: valueLabel.leadingAnchor, constant: -16),
            ])
            if liveValue {
                valueLabel.widthAnchor.constraint(equalToConstant: valueWidth).isActive = true
            } else {
                valueLabel.widthAnchor.constraint(lessThanOrEqualTo: view.widthAnchor, multiplier: 0.65).isActive = true
            }
        } else {
            label.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -20).isActive = true
        }
        item.view = view
        menu.addItem(item)
        return valueLabel.map { MenuValueField(item: item, label: $0, titleLabel: label, title: spokenTitle) }
    }

    /// `title` with `project` at its end dimmed.
    private static func dimmed(_ project: String, endOf title: String) -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingMiddle
        let text = NSMutableAttributedString(
            string: title,
            attributes: [
                .font: NSFont.menuFont(ofSize: 0), .foregroundColor: NSColor.labelColor, .paragraphStyle: paragraph,
            ])
        let length = (project as NSString).length
        text.addAttribute(
            .foregroundColor, value: NSColor.secondaryLabelColor,
            range: NSRange(location: text.length - length, length: length))
        return text
    }

    @discardableResult
    private func addAction(
        _ title: String, action: TrackerMenuCommand.Action?, enabled: Bool = true,
        to menu: NSMenu
    ) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: itemAction, keyEquivalent: "")
        item.target = target
        item.representedObject = action.map { TrackerMenuCommand(action: $0, connection: connection) }
        item.isEnabled = enabled
        menu.addItem(item)
        return item
    }
}
