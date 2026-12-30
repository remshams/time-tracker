import SwiftUI
import TrackerClient

/// The destination search of a dialog that moves worklog time: a search field in a box, then the matching tasks in a
/// box of fixed height, so the sheet keeps its size while a search runs or finds nothing. The tasks stand below their
/// projects, or have them at the trailing edge while the list has no headings. The arrow keys change the selection while
/// the field has focus, which it takes when the picker appears.
struct WorklogDestinationPicker: View {
    /// Prefixes the accessibility identifiers, such as `worklog-move`.
    let identifier: String
    @Binding var query: String
    @Binding var selection: String?
    let groups: [WorklogDestinationGroup]
    let isSearching: Bool
    var resultsHeight = DialogSize.listHeight
    let moveSelection: (Int) -> Void
    let submit: () -> Void
    /// Reloads the candidates after a failed search. The empty list offers it as a button while it is set.
    var reload: (() -> Void)? = nil
    @FocusState private var searchFocused: Bool

    /// Next to a long task name, the project keeps at least this width.
    private static let readableProject: CGFloat = 96

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.large) {
            DialogSection(field: $searchFocused) {
                HStack(spacing: Spacing.small) {
                    TextField("Search destination tasks", text: $query, prompt: Text("Search destination tasks"))
                        .textFieldStyle(.plain)
                        .font(TextRole.body)
                        .disableAutocorrection(true)
                        .focused($searchFocused)
                        .accessibilityIdentifier("\(identifier).search")
                        .onKeyPress(.upArrow) {
                            moveSelection(-1)
                            return .handled
                        }
                        .onKeyPress(.downArrow) {
                            moveSelection(1)
                            return .handled
                        }
                        .onSubmit { submit() }
                    // The spinner sits in the field's row, so a search doesn't push the list down.
                    DelayedProgressIndicator(isBusy: isSearching, identifier: "\(identifier).search-progress")
                }
            }

            destinations
        }
        // In a sheet that is already open, the field can't take the focus in the update that adds it, and the request would
        // be lost. So it waits for the next one.
        .onAppear { Task { searchFocused = true } }
    }

    private var destinations: some View {
        Group {
            if groups.isEmpty {
                if !isSearching {
                    VStack(spacing: Spacing.small) {
                        Text(query.isEmpty ? "No available destination tasks." : "No matching tasks.")
                            .accessibilityIdentifier("\(identifier).empty")
                            .foregroundStyle(.secondary)
                        if let reload {
                            Button("Reload destinations", action: reload)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    Color.clear
                }
            } else {
                ScrollViewReader { proxy in
                    List(selection: $selection) {
                        ForEach(groups) { group in
                            // A row and not a section's header, which would stay at the top and cover the selected task.
                            if let heading = group.heading {
                                WorklogDestinationHeading(title: heading)
                                    .selectionDisabled()
                                    .id(group.id)
                            }
                            rows(group)
                        }
                    }
                    .listStyle(.plain)
                    .scrollContentBackground(.hidden)
                    .disabled(isSearching)
                    .onChange(of: selection) { old, new in
                        if let new { proxy.scrollTo(scrollTarget(from: old, to: new)) }
                    }
                }
            }
        }
        .frame(height: resultsHeight)
        .dialogGroup()
    }

    /// What to scroll to so the task `new` shows: the task, or its project's heading above it on the way up
    /// and after a search.
    private func scrollTarget(from old: String?, to new: String) -> String {
        let ids = groups.flatMap { $0.destinations.map(\.id) }
        let first = groups.first { $0.destinations.first?.id == new }
        guard let first, first.heading != nil, !ids.prefix(while: { $0 != new }).contains(where: { $0 == old })
        else { return new }
        return first.id
    }

    private func rows(_ group: WorklogDestinationGroup) -> some View {
        ForEach(group.destinations) { destination in
            HStack(spacing: Spacing.small) {
                WorklogDestinationIndicator(taskID: destination.id)
                Text(destination.name)
                    .lineLimit(2)
                    .help(destination.name)
                    // The heading is out of sight for VoiceOver, so a grouped row names its project itself.
                    .accessibilityLabel(
                        [destination.name, group.heading == nil ? nil : destination.projectName].compactMap(\.self)
                            .joined(separator: ", ")
                    )
                    .accessibilityIdentifier("\(identifier).candidate.\(destination.id)")
                    .layoutPriority(1)
                Spacer(minLength: Spacing.small)
                if group.heading == nil, let projectName = destination.projectName {
                    ShortenedToFit(readableWidth: Self.readableProject) {
                        Text(projectName).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
                    }
                    .help(projectName)
                }
            }
            .tag(destination.id)
            .id(destination.id)
        }
    }
}

/// A project above its tasks, styled like the sidebar's heading.
private struct WorklogDestinationHeading: View {
    let title: String

    var body: some View {
        Text(title)
            .font(TextRole.groupHeading)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .truncationMode(.tail)
            .help(title)
            .accessibilityAddTraits(.isHeader)
    }
}

/// A destination's color mark, as the sidebar shows it: whether it runs and whether it has time today.
private struct WorklogDestinationIndicator: View {
    let taskID: String
    @Environment(TrackingStore.self) private var tracking
    @Environment(DailyTotalsStore.self) private var dailyTotals

    var body: some View {
        TaskIndicatorView(
            taskID: taskID, isRunning: tracking.active?.taskId == taskID,
            hasTimeToday: dailyTotals.taskTotal(taskID: taskID).content?.hasTime == true)
    }
}
