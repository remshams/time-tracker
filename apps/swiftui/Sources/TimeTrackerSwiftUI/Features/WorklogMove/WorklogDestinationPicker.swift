import SwiftUI
import TrackerClient

/// The destination search of a dialog that moves worklog time: a search field in a box, then the matching tasks with
/// their projects in a box of fixed height, so the sheet keeps its size while a search runs or finds nothing. The
/// arrow keys change the selection while the field has focus, which it takes when the picker appears.
struct WorklogDestinationPicker: View {
    /// Prefixes the accessibility identifiers, such as `worklog-move`.
    let identifier: String
    @Binding var query: String
    @Binding var selection: String?
    let candidates: [WorklogMoveCandidate]
    let isSearching: Bool
    let isEnabled: Bool
    var resultsHeight = DialogSize.listHeight
    let moveSelection: (Int) -> Void
    let submit: () -> Void
    /// Reloads the candidates after a failed search. The empty list offers it as a button while it is set.
    var reload: (() -> Void)? = nil
    @FocusState private var searchFocused: Bool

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
                        .disabled(!isEnabled)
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
            if candidates.isEmpty {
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
                        ForEach(candidates) { candidate in
                            HStack(spacing: Spacing.small) {
                                WorklogDestinationIndicator(taskID: candidate.id)
                                Text(candidate.name)
                                    .lineLimit(2)
                                    .help(candidate.name)
                                    .accessibilityIdentifier("\(identifier).candidate.\(candidate.id)")
                                Spacer(minLength: Spacing.small)
                                WorklogDestinationProject(taskID: candidate.id)
                            }
                            .tag(candidate.id)
                            .id(candidate.id)
                        }
                    }
                    .listStyle(.plain)
                    .scrollContentBackground(.hidden)
                    .disabled(!isEnabled || isSearching)
                    .onChange(of: selection) { _, taskID in
                        if let taskID { proxy.scrollTo(taskID) }
                    }
                }
            }
        }
        .frame(height: resultsHeight)
        .dialogGroup()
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

/// The project that the moved time would count towards. A task without a project shows nothing.
private struct WorklogDestinationProject: View {
    let taskID: String
    @Environment(TaskCatalogStore.self) private var catalog
    @Environment(ProjectStore.self) private var projects

    var body: some View {
        if let task = catalog.tasks.first(where: { $0.id == taskID }), let project = projects.project(of: task) {
            Text(project.name)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
                .help(project.name)
        }
    }
}
