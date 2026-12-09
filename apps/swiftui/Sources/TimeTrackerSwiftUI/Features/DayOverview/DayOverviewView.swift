import SwiftUI
import TrackerClient

/// The day overview in the main window's detail: the selected day's name, the strip of the last 7 days, the timeline
/// and the totals column, which the selected worklog's inspector replaces. A narrow detail moves the totals or the
/// inspector under the strip. Before the first reply it shows the load's
/// progress or error, and for a server without the overview read, a request to update the server.
struct DayOverviewView: View {
    @Environment(DayOverviewStore.self) private var store

    var body: some View {
        Group {
            if store.needsServerUpdate {
                DayOverviewNotice(
                    systemImage: "arrow.down.circle", text: "The server needs an update to show the day overview",
                    identifier: "day-overview.needs-update")
            } else if let day = store.selectedDay {
                DayOverviewContent(day: day)
            } else if let error = store.error {
                DayOverviewError(error: error)
                    .padding(Spacing.xLarge)
            } else {
                DelayedProgressIndicator(isBusy: store.isLoading, title: "Loading", identifier: "day-overview.loading")
                    .padding(Spacing.xLarge)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(.background)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("day-overview")
    }
}

private struct DayOverviewContent: View {
    let day: DayOverviewDay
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
                            CompactTaskTotals(day: day)
                        }
                    }
                    if let error = store.error { DayOverviewError(error: error) }
                }
                .padding(.horizontal, compact ? Spacing.large : Spacing.xLarge)
                .padding(.top, compact ? Spacing.xSmall : Spacing.small)
                .padding(.bottom, compact ? Spacing.small : Spacing.medium)
                Divider()
                if day.segments.isEmpty {
                    EmptyDay()
                } else {
                    HStack(alignment: .top, spacing: 0) {
                        DayTimeline(day: day, isToday: day.date == store.days.last?.date, compact: compact)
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

private struct DayOverviewNotice: View {
    let systemImage: String
    let text: String
    let identifier: String

    var body: some View {
        Label(text, systemImage: systemImage)
            .font(TextRole.placeholder)
            .foregroundStyle(.secondary)
            .padding(Spacing.xLarge)
            .accessibilityIdentifier(identifier)
    }
}

/// Why the last load failed, with a button that loads the overview again. The days of an earlier reply stay below it.
private struct DayOverviewError: View {
    let error: String
    @Environment(DayOverviewStore.self) private var store

    var body: some View {
        HStack(spacing: Spacing.medium) {
            Label {
                Text(error).textSelection(.enabled)
                    .accessibilityIdentifier("day-overview.error")
            } icon: {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(ColorRole.error)
            }
            Spacer(minLength: Spacing.small)
            Button("Retry") { store.reload() }
                .accessibilityIdentifier("day-overview.retry")
        }
        .font(TextRole.detail)
        .padding(Spacing.medium)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: CornerRadius.medium))
        .overlay {
            RoundedRectangle(cornerRadius: CornerRadius.medium)
                .stroke(.quaternary, lineWidth: BorderWidth.hairline)
        }
    }
}
