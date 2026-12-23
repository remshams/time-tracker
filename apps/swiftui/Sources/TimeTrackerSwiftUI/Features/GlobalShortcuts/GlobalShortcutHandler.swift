import AppKit
import Carbon
import Combine
import TrackerClient

/// Keeps the two global shortcuts, Open menu and Open Quick Track, registered with macOS. It registers the saved
/// shortcuts, registers them again when the keyboard layout changes, lets the store register a new
/// shortcut, and reports errors there. Creating it registers the shortcuts and replaces the store's
/// `registerShortcut`, so the app creates one.
final class GlobalShortcutHandler {
    private let store: GlobalShortcutsStore
    private let registration: GlobalShortcutRegistration
    private var layoutChanges: AnyCancellable?

    init(
        store: GlobalShortcutsStore, toggleMenu: @escaping @MainActor () -> Void,
        openQuickTrack: @escaping @MainActor () -> Void
    ) {
        self.store = store
        let registration = GlobalShortcutRegistration(toggleMenu: toggleMenu, openQuickTrack: openQuickTrack)
        self.registration = registration
        store.registerShortcut = { [weak registration] action, shortcut in
            do {
                try registration?.register(action, shortcut)
                return nil
            } catch { return error.localizedDescription }
        }
        registerSavedShortcuts()
        layoutChanges = DistributedNotificationCenter.default()
            .publisher(for: Notification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String))
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                MainActor.assumeIsolated { self?.registerSavedShortcuts() }
            }
    }

    /// Lets the shortcut close the open menu, which suspends the global registration.
    func beginMenuTracking(dismiss: @escaping @MainActor () -> Void) {
        registration.beginMenuTracking(dismiss: dismiss)
    }

    func endMenuTracking() {
        registration.endMenuTracking()
        registerSavedShortcuts()
    }

    /// Registers both saved global shortcuts for the current keyboard layout and reports the errors, if any. A shortcut
    /// that fails has no registered hotkey afterwards.
    private func registerSavedShortcuts() {
        // After a layout change, Open menu can need the key that Open Quick Track still holds from the previous layout.
        // The first pass frees it.
        _ = registerEachSaved()
        let errors = registerEachSaved()
        store.reportRegistrationError(errors.isEmpty ? nil : errors.joined(separator: " "))
    }

    /// Registers each saved shortcut, even when one fails, and returns the errors.
    private func registerEachSaved() -> [String] {
        GlobalShortcutAction.allCases.compactMap { action in
            do {
                try registration.registerSaved(action, store.shortcuts[action])
                return nil
            } catch { return error.localizedDescription }
        }
    }
}
