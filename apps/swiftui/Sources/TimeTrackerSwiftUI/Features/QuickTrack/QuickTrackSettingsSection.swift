import SwiftUI
import TrackerClient

/// The Settings section for Quick Track: how far apart the suggested times are when a switch started earlier.
struct QuickTrackSettingsSection: View {
    @Environment(QuickTrackStore.self) private var quickTrack

    var body: some View {
        Section("Quick Track") {
            Picker(
                "Suggested start times",
                selection: Binding(
                    get: { quickTrack.switchTimeInterval },
                    set: { quickTrack.setSwitchTimeInterval($0) }
                )
            ) {
                ForEach(SwitchTimeInterval.allCases) { interval in
                    Text(interval.title).tag(interval)
                }
            }
            .accessibilityIdentifier("settings.switch-time-interval")
            Text("Press Tab on a task in Quick Track to switch as of an earlier time. It suggests these times.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
