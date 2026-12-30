import SwiftUI
import TrackerClient

/// The form stays enabled while a request runs, because a disabled field loses the focus and the user couldn't type the
/// correction after a failed one.
struct ConnectionSettingsSection: View {
    @Bindable var draft: ConnectionDraftStore

    var body: some View {
        Section("Connection") {
            Picker("Data source", selection: $draft.editedSettings.mode) {
                ForEach(ConnectionMode.allCases) { mode in
                    Text(mode.label).tag(mode)
                }
            }
            .accessibilityIdentifier("connection.mode")

            if draft.settings.mode == .server {
                TextField(
                    "Server URL", text: $draft.editedSettings.serverURL,
                    prompt: Text("http://server-address:port")
                )
                .textFieldStyle(.roundedBorder)
                .disableAutocorrection(true)
                .accessibilityIdentifier("connection.server-url")
                Text("Enter the full HTTP or HTTPS address of your tracker server.")
                    .foregroundStyle(.secondary)
            } else {
                Text("Use the task database stored on this Mac.")
                    .foregroundStyle(.secondary)
            }
        }
    }
}
