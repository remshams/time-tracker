import SwiftUI
import TrackerClient

struct SettingsView: View {
    @State private var connectionDraft: ConnectionDraftStore

    init(connection: ConnectionStore, client: any TrackerClient) {
        _connectionDraft = State(initialValue: ConnectionDraftStore(connection: connection, client: client))
    }

    var body: some View {
        Form {
            ConnectionSettingsSection(draft: connectionDraft)
            TrackingSettingsSection()
            TaskSettingsSection()
            QuickTrackSettingsSection()
            MenuBarSettingsSection()
            GlobalShortcutSettingsSection()
            ConnectionActionsSection(draft: connectionDraft)
            CurrentConnectionSection()
        }
        .formStyle(.grouped)
        .frame(width: 540)
        // Outside the Form, so that scrolling a section in and out of view doesn't reset the draft.
        .onAppear { connectionDraft.reset() }
    }
}
