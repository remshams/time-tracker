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
                    get: { quickTrack.switchTimeStep },
                    set: { quickTrack.setSwitchTimeStep($0) }
                )
            ) {
                ForEach(SwitchTimeStep.allCases) { step in
                    Text(step.title).tag(step)
                }
            }
            .accessibilityIdentifier("settings.switch-time-step")
            Text("Press Tab on a task in Quick Track to switch as of an earlier time. It suggests these times.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
