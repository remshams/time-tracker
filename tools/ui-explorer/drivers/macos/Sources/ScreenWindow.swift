import AppKit

/// A window of any app, as macOS shows it now.
struct ScreenWindow {
    let owner: pid_t
    let layer: Int?
    let frame: CGRect

    var isMenuBar: Bool { layer == Int(CGWindowLevelForKey(.mainMenuWindow)) }

    /// Parts of the system, such as the Dock, cover each display with a window that lets clicks through. A smaller one is
    /// a dialog or a panel.
    var coversADisplay: Bool { frame.width >= NSScreen.screens.map(\.frame.width).min() ?? 0 }

    /// The list begins with the window in front.
    static func all() -> [ScreenWindow] {
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
        return windows.compactMap { window in
            guard let bounds = window[kCGWindowBounds as String] as? NSDictionary,
                let frame = CGRect(dictionaryRepresentation: bounds),
                let owner = window[kCGWindowOwnerPID as String] as? pid_t
            else { return nil }
            return ScreenWindow(owner: owner, layer: window[kCGWindowLayer as String] as? Int, frame: frame)
        }
    }
}
