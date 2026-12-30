import SwiftUI
import TrackerClient

struct ConnectionSummary: View {
    @Environment(ConnectionStore.self) private var connection

    var body: some View {
        let local = connection.settings.mode == .local
        let source = local ? connection.settings.mode.label : connection.settings.serverURL
        HStack(spacing: Spacing.medium) {
            Image(systemName: local ? "internaldrive" : "network")
                .foregroundStyle(
                    connection.stale || connection.changing
                        ? Color.secondary : ColorRole.connected)
            VStack(alignment: .leading, spacing: Spacing.xSmall) {
                // The status of the local database is its name.
                if source != connection.statusText {
                    Text(source)
                        .font(TextRole.captionEmphasis)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(source)
                        .accessibilityIdentifier("connection-summary.source")
                }
                Text(connection.statusText)
                    .font(TextRole.caption)
                    .foregroundStyle(.secondary)
                    .help(connection.failure ?? connection.statusText)
                    .accessibilityIdentifier("connection-summary.status")
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            DelayedProgressIndicator(
                isBusy: connection.changing, identifier: "connection-summary.progress")
            if !connection.changing, connection.stale {
                Button("Retry") { connection.refresh() }
                    .accessibilityIdentifier("connection-summary.retry")
            }
        }
        .padding(Spacing.medium)
    }
}
