import Observation

/// Decides whether a dialog can open. The tracker window shows one sheet or alert at a time, and only while the
/// connection is confirmed.
///
/// A dialog store claims the gate while its sheet shows, and `TrackingStore` and
/// `TaskMoveStore` claim it while their error alert shows.
/// Each dialog store's `open` checks `canPresent`, and the views disable the actions that open a dialog from it, so a
/// dialog doesn't open behind another one. The main menu isn't blocked by a sheet, so the New Task command relies on
/// this check. The app reveals the tracker window when a sheet opens.
@Observable
public final class PresentationGate {
    enum Kind {
        case sheet
        case alert
    }

    private let connection: ConnectionStore
    private var claims: [ObjectIdentifier: Kind] = [:]

    init(connection: ConnectionStore) {
        self.connection = connection
    }

    /// True when a dialog can open: the connection is confirmed and no sheet or alert shows.
    public var canPresent: Bool { connection.confirmed && claims.isEmpty }

    /// True while a sheet shows. An error alert alone doesn't count.
    public var showsSheet: Bool { claims.values.contains(.sheet) }

    /// Claims the gate for `holder` while `isShown` is true and releases it otherwise. An unchanged claim leaves the
    /// state alone, so observers aren't notified.
    func update(_ holder: AnyObject, kind: Kind = .sheet, isShown: Bool) {
        let id = ObjectIdentifier(holder)
        let claim = isShown ? kind : nil
        guard claims[id] != claim else { return }
        claims[id] = claim
    }
}
