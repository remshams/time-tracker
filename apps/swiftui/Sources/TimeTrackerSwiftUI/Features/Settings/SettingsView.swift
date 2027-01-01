import SwiftUI
import TrackerClient

struct SettingsView: View {
    @Environment(GlobalShortcutsStore.self) private var globalShortcuts
    @State private var connectionDraft: ConnectionDraftStore

    init(connection: ConnectionStore, client: any TrackerClient) {
        _connectionDraft = State(initialValue: ConnectionDraftStore(connection: connection, client: client))
    }

    var body: some View {
        Form {
            ConnectionSettingsSection(draft: connectionDraft)
            // Return in the server address connects, so the result must show next to the field.
            ConnectionActionsSection(draft: connectionDraft)
            TrackingSettingsSection()
            TaskSettingsSection()
            QuickTrackSettingsSection()
            MenuBarSettingsSection()
            GlobalShortcutSettingsSection()
            CurrentConnectionSection()
        }
        .formStyle(.grouped)
        .frame(width: 540)
        // Outside the Form, so that scrolling a section in and out of view doesn't reset the draft or
        // remove an error.
        .onAppear {
            connectionDraft.reset()
            globalShortcuts.clearValidationError()
        }
    }
}
