import Foundation
import Observation
import TrackerClient

/// Holds the unsaved data source shown in Settings and the result of testing or adopting it.
@Observable
final class ConnectionDraftStore {
    private let connection: ConnectionStore
    // Connection tests go straight to the client; they don't touch the stores.
    private let client: any TrackerClient

    private(set) var settings: ConnectionSettings
    /// Whether a connection test or change runs, also one that an earlier presentation of Settings started.
    private(set) var operationPending = false
    private(set) var resultMessage: String?
    private(set) var resultSucceeded = false

    init(connection: ConnectionStore, client: any TrackerClient) {
        self.connection = connection
        self.client = client
        settings = connection.settings
    }

    /// The draft as the Settings form edits it. An edit clears the last result.
    var editedSettings: ConnectionSettings {
        get { settings }
        set {
            guard newValue != settings else { return }
            settings = newValue
            resultMessage = nil
        }
    }

    var missingEndpoint: Bool {
        settings.mode == .server && settings.serverURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Starts a new presentation with the current settings and no result. A request of the last one may still run.
    func reset() {
        settings = connection.settings
        resultMessage = nil
    }

    func testConnection() {
        guard !operationPending else { return }
        let settings = beginRequest()
        Task {
            do {
                try await testConnectionSettings(settings, client: self.client)
                self.finishRequest(
                    for: settings, succeeded: true,
                    message: "Connection succeeded. Click Connect to use this data source.")
            } catch {
                self.finishRequest(for: settings, succeeded: false, message: error.localizedDescription)
            }
        }
    }

    /// Switches to the draft. The draft then shows the settings in use, also when it was edited meanwhile.
    func connect() {
        guard !operationPending else { return }
        let settings = beginRequest()
        Task {
            if await self.connection.connect(settings) {
                self.settings = self.connection.settings
                self.finishRequest(
                    for: self.settings, succeeded: true,
                    message: "Connected. This data source will be used next time you open the app.")
            } else {
                self.finishRequest(
                    for: settings, succeeded: false,
                    message: self.connection.message ?? "Could not connect. Please try again.")
            }
        }
    }

    private func beginRequest() -> ConnectionSettings {
        operationPending = true
        resultMessage = nil
        return settings
    }

    /// Shows the result of a request, unless the draft has changed since: the result says nothing about the new one.
    private func finishRequest(for settings: ConnectionSettings, succeeded: Bool, message: String) {
        operationPending = false
        guard settings == self.settings else { return }
        resultSucceeded = succeeded
        resultMessage = message
    }
}
