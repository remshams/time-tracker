import AppKit
import SwiftUI
import TrackerClient

/// Sizes of the Quick Track dialog.
enum QuickTrackLayout {
    static let width: CGFloat = 560
    static let rowHeight: CGFloat = 32
    /// A project's heading above its tasks.
    static let headingHeight: CGFloat = 28
    /// How much of a long project name stays beside a long task name.
    static let minimumProjectWidth: CGFloat = 110
    /// The project line shows this many other matches, or more while none is picked. It counts the rest.
    static let otherProjects = 3
    static let unpickedProjects = 5
    /// Transparent space around the dialog inside its panel. The panel would cut off the glass's shadow without it.
    static let shadowMargin: CGFloat = 60
    /// The list shows this many rows before it scrolls.
    static let visibleRows = 10
    /// How far below the top of the screen's visible area the dialog's top edge sits, as a share of its height.
    static let topOffsetRatio: CGFloat = 0.22
    /// The scroll ID of the "Create and start" row.
    static let createRowID = "quick-track.create"
}

/// The Quick Track dialog: a search field, the running task with today's total, status lines and the task list.
///
/// Keyboard focus stays in the search field. The arrow keys move the store's highlight and Return acts on it.
struct QuickTrackView: View {
    let store: QuickTrackStore
    @FocusState private var searchFocused: Bool

    var body: some View {
        let content = store.content
        VStack(spacing: 0) {
            searchField(isPickingTime: content.since != nil, hasProjects: content.hasProjects)
            if content.since == nil, let project = content.project {
                QuickTrackProjectLine(choice: project, pick: { store.setQuery($0.text) })
            }
            Divider()
            if content.since == nil {
                QuickTrackHeaderRow(
                    header: content.header, isHighlighted: content.highlight == .header,
                    stop: { act(on: .header) })
            }
            if !content.statusLines.isEmpty {
                QuickTrackStatusLines(lines: content.statusLines)
            }
            if content.since == nil { Divider() }
            if let since = content.since {
                QuickTrackSinceSection(since: since, choose: { store.chooseSince($0) })
            } else {
                taskList(content)
            }
            Divider()
            QuickTrackKeyHints(content: content)
        }
        .frame(width: QuickTrackLayout.width)
        .glassEffect(.regular, in: .rect(cornerRadius: CornerRadius.large))
        .padding(QuickTrackLayout.shadowMargin)
        .onAppear { searchFocused = true }
        .onChange(of: store.isPresented) { _, isPresented in
            // The panel becomes key after the store opens, so the focus moves on the next turn of the run loop.
            if isPresented {
                DispatchQueue.main.async { searchFocused = true }
            } else {
                searchFocused = false
            }
        }
        .onChange(of: announcement(content)) { _, text in
            if let text { AccessibilityNotification.Announcement(text).post() }
        }
        .onChange(of: content.statusLines) { old, new in
            // The focus stays in the search field, so VoiceOver wouldn't read an error that appears here.
            let added = new.filter { !old.contains($0) }
            if store.isPresented, !added.isEmpty {
                AccessibilityNotification.Announcement(added.joined(separator: " ")).post()
            }
        }
    }

    private func searchField(isPickingTime: Bool, hasProjects: Bool) -> some View {
        HStack(spacing: Spacing.small) {
            Image(systemName: isPickingTime ? "clock.arrow.circlepath" : "magnifyingglass")
                .font(TextRole.prominentInput)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            TextField(
                isPickingTime
                    ? "Since when? 9:45, or -15 for 15 minutes ago"
                    : hasProjects ? "Start tracking a task, # for a project" : "Start tracking a task",
                text: Binding(get: { store.fieldText }, set: { store.setFieldText($0) })
            )
            .textFieldStyle(.plain)
            .font(TextRole.prominentInput)
            .focused($searchFocused)
            .accessibilityIdentifier("quick-track.search")
            .accessibilityLabel(isPickingTime ? "Start time" : "Search tasks")
            .onSubmit { store.activate() }
            .onKeyPress(.downArrow) {
                store.moveHighlight(down: true)
                return .handled
            }
            .onKeyPress(.upArrow) {
                store.moveHighlight(down: false)
                return .handled
            }
            .onKeyPress(.escape) {
                store.cancel()
                return .handled
            }
            .onKeyPress(.tab) {
                // Tab inside the step does nothing.
                if !isPickingTime && !store.beginSince() { store.onReject() }
                return .handled
            }
            .onKeyPress(.leftArrow) { store.moveSince(earlier: true) ? .handled : .ignored }
            .onKeyPress(.rightArrow) { store.moveSince(earlier: false) ? .handled : .ignored }
        }
        .padding(.horizontal, Spacing.large)
        .padding(.vertical, Spacing.medium)
    }

    private func taskList(_ content: QuickTrackContent) -> some View {
        let count = content.tasks.count + (content.createName == nil ? 0 : 1)
        let headings = content.tasks.count { $0.heading != nil }
        let height = min(
            CGFloat(max(count, 1)) * QuickTrackLayout.rowHeight + CGFloat(headings) * QuickTrackLayout.headingHeight,
            CGFloat(QuickTrackLayout.visibleRows) * QuickTrackLayout.rowHeight)
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(content.tasks) { task in
                        // Scrolling to a project's first task also shows the heading.
                        VStack(spacing: 0) {
                            if let heading = task.heading { QuickTrackProjectHeading(title: heading) }
                            QuickTrackTaskRow(
                                task: task, projectName: content.isGrouped ? nil : task.projectName,
                                isHighlighted: content.highlight == .task(task.id),
                                canPickStart: content.canPickStart && task.canStart,
                                start: { act(on: .task(task.id)) },
                                pickStart: { store.beginSince(taskID: task.id) },
                                copyValue: { store.copyValue($0, taskID: task.id) }
                            )
                        }
                        .id(task.id)
                    }
                    if let name = content.createName {
                        QuickTrackCreateRow(
                            name: name, projectText: content.createProjectText,
                            isHighlighted: content.highlight == .create, isEnabled: content.canCreate,
                            isCreating: store.isCreating,
                            create: { act(on: .create) }
                        )
                        .id(QuickTrackLayout.createRowID)
                    }
                    if content.tasks.isEmpty && content.createName == nil {
                        Text(store.isSearching ? "" : content.emptyText)
                            .font(TextRole.detail)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, minHeight: QuickTrackLayout.rowHeight)
                            .accessibilityIdentifier("quick-track.empty")
                    }
                }
                .padding(.horizontal, Spacing.small)
            }
            .scrollIndicators(.automatic)
            .frame(height: height)
            .padding(.vertical, Spacing.xSmall)
            .onChange(of: content.highlight) { _, highlight in
                switch highlight {
                case .task(let id): proxy.scrollTo(id)
                case .create: proxy.scrollTo(QuickTrackLayout.createRowID)
                case .header, nil: break
                }
            }
        }
    }

    /// Runs a clicked row right away, like Return on that row.
    private func act(on row: QuickTrackHighlight) { store.activate(row) }

    /// The result count VoiceOver reads once a search for a typed query finishes.
    private func announcement(_ content: QuickTrackContent) -> String? {
        guard !store.isSearching, !store.query.isEmpty else { return nil }
        let count = content.tasks.count == 1 ? "1 task" : "\(content.tasks.count) tasks"
        guard let picked = content.project?.picked else { return count }
        return picked.isNew ? "New project \(picked.title)" : "\(picked.title), \(count)"
    }
}

/// The running task with its elapsed time and a stop button, or the header's title, and today's total.
private struct QuickTrackHeaderRow: View {
    let header: QuickTrackHeader
    let isHighlighted: Bool
    let stop: () -> Void

    var body: some View {
        HStack(spacing: Spacing.small) {
            if let taskID = header.taskID {
                TaskIndicatorView(taskID: taskID, isRunning: true, hasTimeToday: true)
            } else {
                Image(systemName: header.isUnavailable ? "wifi.slash" : "circle.dashed")
                    .foregroundStyle(.secondary)
                    .frame(width: IconSize.regular, height: IconSize.regular)
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: Spacing.xxSmall) {
                Text(header.title)
                    .font(TextRole.heading)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if let elapsed = header.elapsedText {
                    HStack(spacing: Spacing.small) {
                        Text(elapsed.text)
                            .font(TextRole.duration(.caption))
                            .fixedSize()
                            .accessibilityLabel(elapsed.spoken)
                        if let project = header.projectName {
                            Text(project)
                                .font(TextRole.caption)
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }
                    }
                    .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: Spacing.medium)
            if header.isRunning {
                Button("Stop", systemImage: "stop.fill", action: stop)
                    .controlSize(.small)
                    .disabled(!header.canStop)
                    .help("Stop tracking")
                    .accessibilityLabel("Stop tracking")
                    // Return stops the task while the header is highlighted. macOS drops the value of a container, so
                    // the button carries it.
                    .accessibilityValue(isHighlighted ? "Highlighted" : "")
                    .accessibilityIdentifier("quick-track.stop")
            }
            VStack(alignment: .trailing, spacing: Spacing.xxSmall) {
                Text("Today")
                    .font(TextRole.caption)
                    .foregroundStyle(.secondary)
                Text(header.totalText.text)
                    .font(TextRole.duration())
                    .accessibilityLabel(header.totalText.spoken)
            }
            .help(header.totalsExplanation)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("quick-track.total")
        }
        .padding(.horizontal, Spacing.medium)
        .padding(.vertical, Spacing.small)
        .background(highlightBackground(isHighlighted))
        .padding(.horizontal, Spacing.small)
        .padding(.vertical, Spacing.xSmall)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(header.isRunning ? "Tracking \(header.title)" : header.title)
        .accessibilityIdentifier("quick-track.header")
    }
}

/// The project that the text after the `#` picks, and the other matches. A click on one of them picks it.
private struct QuickTrackProjectLine: View {
    let choice: QuickTrackProjectChoice
    let pick: (QuickTrackProjectMatch) -> Void

    private var isNew: Bool { choice.picked?.isNew == true }
    private var shown: ArraySlice<QuickTrackProjectMatch> {
        choice.others.prefix(choice.picked == nil ? QuickTrackLayout.unpickedProjects : QuickTrackLayout.otherProjects)
    }

    var body: some View {
        HStack(spacing: Spacing.small) {
            Image(systemName: isNew ? "folder.badge.plus" : "folder")
                .frame(width: IconSize.regular)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            if let picked = choice.picked {
                Text(isNew ? "New project \u{201C}\(picked.title)\u{201D}" : picked.title)
                    .font(TextRole.detailEmphasis)
                    .truncationMode(.tail)
                    .help(picked.title)
                    .accessibilityLabel(isNew ? "New project \(picked.title)" : "Project \(picked.title)")
                if !shown.isEmpty {
                    Text("or").foregroundStyle(.tertiary).fixedSize().accessibilityHidden(true)
                }
            }
            ForEach(shown) { match in
                Button(match.project.title) { pick(match) }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .truncationMode(.tail)
                    .help("Pick \(match.project.title)")
                    .accessibilityLabel("Pick \(match.project.title)")
            }
            if choice.others.count > shown.count {
                Text("+\(choice.others.count - shown.count)")
                    .foregroundStyle(.tertiary)
                    .fixedSize()
                    .accessibilityLabel("\(choice.others.count - shown.count) more")
            }
            Spacer(minLength: 0)
        }
        .font(TextRole.detail)
        .lineLimit(1)
        .padding(.horizontal, Spacing.large)
        .padding(.bottom, Spacing.medium)
    }
}

/// A project above its tasks, styled like the sidebar's heading.
private struct QuickTrackProjectHeading: View {
    let title: String

    var body: some View {
        Text(title)
            .font(TextRole.groupHeading)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .truncationMode(.tail)
            .padding(.bottom, Spacing.xSmall)
            .frame(
                maxWidth: .infinity, minHeight: QuickTrackLayout.headingHeight,
                maxHeight: QuickTrackLayout.headingHeight,
                alignment: .bottomLeading
            )
            .padding(.horizontal, Spacing.small)
            .accessibilityAddTraits(.isHeader)
    }
}

/// A project's name behind a task's name. A long task name leaves it some room.
private struct QuickTrackProjectName: View {
    let name: String

    var body: some View {
        ViewThatFits(in: .horizontal) {
            Text(name).fixedSize()
            Text(name).truncationMode(.tail).frame(minWidth: QuickTrackLayout.minimumProjectWidth, alignment: .leading)
        }
        .font(TextRole.detail)
        .foregroundStyle(.secondary)
        .lineLimit(1)
        .help(name)
    }
}

/// Connection, auto-pause, tracking and search messages.
private struct QuickTrackStatusLines: View {
    let lines: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.xxSmall) {
            ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                Text(line)
            }
        }
        .font(TextRole.caption)
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, Spacing.large)
        .padding(.bottom, Spacing.small)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("quick-track.status")
    }
}

/// A task with its color mark and its time today.
private struct QuickTrackTaskRow: View {
    let task: QuickTrackTask
    /// The project beside the task's name, or `nil` when a heading or nothing shows it.
    let projectName: String?
    let isHighlighted: Bool
    let canPickStart: Bool
    let start: () -> Void
    let pickStart: () -> Void
    let copyValue: (TaskCopyAction) -> String?
    @State private var isHovered = false

    var body: some View {
        HStack(spacing: Spacing.small) {
            // The row's own accessibility element ends before the button, so the button stays reachable on its own.
            HStack(spacing: Spacing.small) {
                TaskIndicatorView(taskID: task.id, isRunning: false, hasTimeToday: task.durationText != nil)
                Text(task.task.name)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if let projectName { QuickTrackProjectName(name: projectName) }
                Spacer(minLength: Spacing.medium)
            }
            .contentShape(Rectangle())
            .accessibilityElement(children: .ignore)
            .accessibilityAddTraits(.isButton)
            .accessibilityLabel(accessibilityLabel)
            .accessibilityValue(isHighlighted ? "Highlighted" : "")
            .accessibilityIdentifier("quick-track.task.\(task.id)")
            .accessibilityAction(.default, start)
            // VoiceOver reaches the step from any row, not only the highlighted one that shows the button.
            .accessibilityActions {
                if canPickStart { Button("Started earlier", action: pickStart) }
            }
            if canPickStart && (isHighlighted || isHovered) {
                QuickTrackStartedEarlierButton(action: pickStart)
            }
            if let duration = task.durationText {
                Text(duration.text)
                    .font(TextRole.duration())
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, Spacing.small)
        .frame(height: QuickTrackLayout.rowHeight)
        .background(highlightBackground(isHighlighted, hovered: isHovered))
        .opacity(task.canStart ? Emphasis.full : Emphasis.disabled)
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
        .onTapGesture(perform: start)
        .contextMenu {
            ForEach(TaskCopyAction.allCases, id: \.self) { action in
                let value = copyValue(action)
                Button(action.title) { if let value { TaskPasteboard.copy(value) } }
                    .disabled(value == nil)
                    .accessibilityIdentifier("quick-track.copy.\(task.id).\(action.rawValue)")
            }
        }
        .help(task.canStart ? "Start tracking \(task.task.name)" : "Tracking is unavailable right now")
    }

    private var accessibilityLabel: String {
        let time = task.durationText.map { "\($0.spoken) today" } ?? "no time today"
        let project = task.projectName.map { ", \($0)" } ?? ""
        return "\(task.task.name)\(project), \(time)\(task.canStart ? "" : ", unavailable")"
    }
}

/// The highlighted or hovered row's button that opens the since step, labeled with its Tab key.
private struct QuickTrackStartedEarlierButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: Spacing.xSmall) {
                Image(systemName: "clock.arrow.circlepath")
                Text("Started earlier")
                Text("tab")
                    .font(TextRole.captionEmphasis)
                    .padding(.horizontal, Spacing.xSmall)
                    .background(
                        RoundedRectangle(cornerRadius: CornerRadius.small).stroke(
                            .secondary, lineWidth: BorderWidth.hairline))
            }
            .font(TextRole.caption)
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .help("Switch as of an earlier time")
        .accessibilityLabel("Started earlier")
        .accessibilityIdentifier("quick-track.started-earlier")
    }
}

/// The row that creates a task named after the search text and starts it.
private struct QuickTrackCreateRow: View {
    let name: String
    let projectText: String?
    let isHighlighted: Bool
    let isEnabled: Bool
    let isCreating: Bool
    let create: () -> Void
    @State private var isHovered = false

    var body: some View {
        HStack(spacing: Spacing.small) {
            Image(systemName: "plus.circle")
                .foregroundStyle(.secondary)
                .frame(width: IconSize.regular, height: IconSize.regular)
            Text(isCreating ? "Creating \u{201C}\(name)\u{201D}" : "Create and start \u{201C}\(name)\u{201D}")
                .lineLimit(1)
                .truncationMode(.middle)
            if let projectText { QuickTrackProjectName(name: projectText) }
            Spacer(minLength: Spacing.medium)
            if isCreating { ProgressView().controlSize(.small) }
        }
        .padding(.horizontal, Spacing.small)
        .frame(height: QuickTrackLayout.rowHeight)
        .background(highlightBackground(isHighlighted, hovered: isHovered))
        .opacity(isEnabled ? Emphasis.full : Emphasis.disabled)
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
        .onTapGesture(perform: create)
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel("Create and start \(name)\(projectText.map { ", \($0)" } ?? "")")
        .accessibilityValue(isHighlighted ? "Highlighted" : "")
        .accessibilityIdentifier(QuickTrackLayout.createRowID)
        .accessibilityAction(.default, create)
    }
}

/// The keys the dialog understands.
private struct QuickTrackKeyHints: View {
    let content: QuickTrackContent

    var body: some View {
        HStack(spacing: Spacing.large) {
            if content.since != nil {
                hint("return", "Switch")
                hint("← →", "Earlier or later")
                hint("esc", "Back")
            } else {
                if content.createProject.isNew && content.createName != nil {
                    hint(content.highlight == .create ? "return" : "↓ return", "Create project and task")
                } else {
                    hint("return", "Start or stop")
                }
                hint("↑ ↓", "Move")
                if content.hasProjects { hint("#", "Project") }
                hint("esc", "Clear or close")
            }
            Spacer()
        }
        .font(TextRole.caption)
        .foregroundStyle(.secondary)
        .padding(.horizontal, Spacing.large)
        .padding(.vertical, Spacing.small)
        .accessibilityHidden(true)
    }

    private func hint(_ key: String, _ action: String) -> some View {
        HStack(spacing: Spacing.xSmall) {
            Text(key).font(TextRole.captionEmphasis)
            Text(action)
        }
    }
}

private func highlightBackground(_ isHighlighted: Bool, hovered: Bool = false) -> some View {
    RoundedRectangle(cornerRadius: CornerRadius.medium)
        .fill(
            isHighlighted
                ? Color.accentColor.opacity(Emphasis.pressedTint)
                : hovered ? Color.primary.opacity(Emphasis.restingTint) : Color.clear)
}
