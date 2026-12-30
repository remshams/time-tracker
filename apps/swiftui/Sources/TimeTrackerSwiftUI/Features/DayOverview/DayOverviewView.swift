import SwiftUI
import TrackerClient

/// The day overview in the main window's detail: the selected day's name, the strip of the last 7 days, the timeline
/// and the totals column, which the selected worklog's inspector replaces. A narrow detail moves the totals or the
/// inspector under the strip. Before the first reply it shows the load's
/// progress or error.
///
/// While the overview has the keyboard focus, the up and down arrows select the previous or next worklog and Escape
/// clears the selection. The whole overview has the focus and not the timeline, so it keeps the focus on a day without
/// worklogs and takes it before the first reply.
struct DayOverviewView: View {
    @Environment(DayOverviewStore.self) private var store
    @Environment(NavigationStore.self) private var navigation
    @FocusState private var isFocused: Bool

    var body: some View {
        // Not a Group, which passes the focus modifiers on to each branch, so the first reply would drop the focus.
        ZStack(alignment: .topLeading) {
            if let day = store.selectedDay {
                DayOverviewContent(day: day, isFocused: $isFocused)
            } else if let error = store.shownError {
                ErrorBanner(message: error, identifier: "day-overview", retry: { store.retry() })
                    .padding(Spacing.xLarge)
            } else {
                DelayedProgressIndicator(isBusy: store.isLoading, title: "Loading", identifier: "day-overview.loading")
                    .padding(Spacing.xLarge)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .focusable()
        .focusEffectDisabled()
        .focused($isFocused)
        .onKeyPress(.upArrow) {
            store.selectAdjacentWorklog(by: -1)
            return .handled
        }
        .onKeyPress(.downArrow) {
            store.selectAdjacentWorklog(by: 1)
            return .handled
        }
        .onKeyPress(.escape) {
            guard store.selectedWorklogID != nil else { return .ignored }
            store.selectWorklog(nil)
            return .handled
        }
        // After the current update, for the reason that the sidebar's list gives.
        .onChange(of: navigation.dayOverviewAwaitsFocus, initial: true) { _, awaitsFocus in
            guard awaitsFocus else { return }
            Task {
                isFocused = true
                navigation.dayOverviewTookFocus()
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Day overview")
        .accessibilityIdentifier("day-overview")
    }
}

private struct DayOverviewContent: View {
    let day: DayOverviewDay
    let isFocused: FocusState<Bool>.Binding
    @Environment(DayOverviewStore.self) private var store

    var body: some View {
        GeometryReader { proxy in
            let compact = proxy.size.width < DayOverviewMetrics.compactWidth
            VStack(spacing: 0) {
                VStack(alignment: .leading, spacing: compact ? Spacing.small : Spacing.medium) {
                    DayOverviewHeader(day: day, compact: compact)
                    DayStrip(compact: compact)
                    if compact && !day.segments.isEmpty {
                        if let segment = store.selectedSegment {
                            CompactWorklogInspector(segment: segment, day: day)
                        } else {
                            CompactTotals(day: day)
                        }
                    }
                    if let error = store.shownError {
                        ErrorBanner(message: error, identifier: "day-overview", retry: { store.retry() })
                    }
                }
                .padding(.horizontal, compact ? Spacing.large : Spacing.xLarge)
                .padding(.top, compact ? Spacing.xSmall : Spacing.small)
                .padding(.bottom, compact ? Spacing.small : Spacing.medium)
                Divider()
                if day.segments.isEmpty {
                    EmptyDay()
                } else {
                    HStack(alignment: .top, spacing: 0) {
                        DayTimeline(day: day, compact: compact, isFocused: isFocused)
                        if !compact {
                            Divider()
                            Group {
                                if let segment = store.selectedSegment {
                                    WorklogInspector(segment: segment, day: day)
                                } else {
                                    DayTotalsColumn(day: day)
                                }
                            }
                            .frame(width: DayOverviewMetrics.totalsColumn)
                        }
                    }
                }
            }
        }
    }
}

/// The day's name and date, and the buttons that step through the days.
private struct DayOverviewHeader: View {
    let day: DayOverviewDay
    let compact: Bool
    @Environment(DayOverviewStore.self) private var store

    var body: some View {
        let format = DayOverviewFormat(store: store)
        HStack(alignment: .firstTextBaseline, spacing: Spacing.medium) {
            Text(format.title(of: day, in: store.days))
                .font(compact ? TextRole.sectionTitle : TextRole.display)
                .lineLimit(1)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("day-overview.title")
            Text(format.subtitle(of: day, in: store.days))
                .font(TextRole.detail)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: Spacing.small)
            ControlGroup {
                Button {
                    store.selectPreviousDay()
                } label: {
                    Label("Previous day", systemImage: "chevron.left")
                }
                .disabled(!store.canSelectPreviousDay)
                .help("Previous day (⌘[)")
                .accessibilityIdentifier("day-overview.previous")
                Button("Today") { store.selectToday() }
                    .disabled(store.isTodaySelected)
                    .help("Today (⌘T)")
                    .accessibilityIdentifier("day-overview.today")
                Button {
                    store.selectNextDay()
                } label: {
                    Label("Next day", systemImage: "chevron.right")
                }
                .disabled(!store.canSelectNextDay)
                .help("Next day (⌘])")
                .accessibilityIdentifier("day-overview.next")
            }
            .controlSize(compact ? .small : .regular)
            .fixedSize()
        }
    }
}

/// A day without worklogs: its total and a note instead of the timeline.
private struct EmptyDay: View {
    var body: some View {
        VStack(spacing: Spacing.small) {
            Text("0:00")
                .font(TextRole.dayTotal)
                .accessibilityIdentifier("day-overview.empty.total")
            Text("Nothing tracked on this day")
                .font(TextRole.placeholder)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("day-overview.empty")
    }
}

/// The word "archived" next to or under the name of an archived task.
struct ArchivedTag: View {
    var body: some View {
        Text("archived")
            .font(TextRole.caption)
            .foregroundStyle(.secondary)
            .fixedSize()
    }
}
