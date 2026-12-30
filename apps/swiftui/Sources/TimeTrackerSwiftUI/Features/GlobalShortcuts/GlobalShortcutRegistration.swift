import AppKit
import Carbon
import TrackerClient

final class GlobalShortcutRegistration {
    private static let signature: OSType = 0x54544D53
    /// One Carbon hotkey. Each registration gets a new identifier, so late events from a replaced hotkey are ignored.
    private struct Slot {
        let shortcut: GlobalShortcut
        let keyCode: UInt32
        /// Nil while the menu is open.
        var hotKey: EventHotKeyRef?
        let identifier: UInt32
    }

    private let actions: [GlobalShortcutAction: @MainActor () -> Void]
    private var slots: [GlobalShortcutAction: Slot] = [:]
    private var lastIdentifier: UInt32 = 0
    private var handler: EventHandlerRef?
    private var menuEventMonitor: Any?
    private var menuRunLoopObserver: CFRunLoopObserver?
    private var dismissTrackedMenu: (@MainActor () -> Void)?
    private var isConsumingTrackedShortcut = false

    /// `toggleMenu` and `openQuickTrack` are the actions of the two global shortcuts.
    init(toggleMenu: @escaping @MainActor () -> Void, openQuickTrack: @escaping @MainActor () -> Void) {
        actions = [.openMenu: toggleMenu, .openQuickTrack: openQuickTrack]
    }

    isolated deinit {
        if let menuEventMonitor { NSEvent.removeMonitor(menuEventMonitor) }
        if let menuRunLoopObserver {
            CFRunLoopRemoveObserver(
                CFRunLoopGetMain(), menuRunLoopObserver,
                CFRunLoopMode(rawValue: RunLoop.Mode.eventTracking.rawValue as CFString))
        }
        for slot in slots.values { if let hotKey = slot.hotKey { UnregisterEventHotKey(hotKey) } }
        if let handler { RemoveEventHandler(handler) }
    }

    /// Registers a saved shortcut for the current keyboard layout. If that fails, nothing stays registered for the
    /// action, because the previous hotkey belongs to the key the shortcut had in an earlier layout.
    func registerSaved(_ action: GlobalShortcutAction, _ shortcut: GlobalShortcut) throws {
        do { try register(action, shortcut) } catch {
            if let hotKey = slots.removeValue(forKey: action)?.hotKey { UnregisterEventHotKey(hotKey) }
            throw error
        }
    }

    /// Registers one global shortcut. If that fails, the action's previous shortcut stays registered. The other global
    /// shortcut always stays registered.
    func register(_ action: GlobalShortcutAction, _ shortcut: GlobalShortcut) throws {
        let slot = slots[action]
        guard !shortcut.modifiers.intersection([.command, .control, .option]).isEmpty else {
            throw GlobalShortcutError.missingModifier
        }
        guard let keyCode = shortcut.isSpace ? UInt32(kVK_Space) : KeyboardLayoutKeyCode.find(for: shortcut)
        else {
            throw GlobalShortcutError.unsupportedKey(shortcut.key)
        }
        if let slot, slot.shortcut == shortcut, slot.keyCode == keyCode, slot.hotKey != nil { return }
        try installHandler()
        let nextIdentifier = lastIdentifier &+ 1
        let hotKeyID = EventHotKeyID(signature: Self.signature, id: nextIdentifier)
        var replacement: EventHotKeyRef?
        #if DEBUG
            var testReservation: EventHotKeyRef?
            if TrackerLaunchConfiguration.uiTestSuite != nil,
                ProcessInfo.processInfo.environment["TT_UI_TEST_CONFLICT_KEY"] == shortcut.key
            {
                RegisterEventHotKey(
                    keyCode, carbonModifiers(shortcut.modifiers),
                    EventHotKeyID(signature: 0x54545549, id: 1),
                    GetEventDispatcherTarget(), 0, &testReservation)
            }
            defer { if let testReservation { UnregisterEventHotKey(testReservation) } }
        #endif
        let status = RegisterEventHotKey(
            keyCode, carbonModifiers(shortcut.modifiers), hotKeyID,
            GetEventDispatcherTarget(), 0, &replacement)
        guard status == noErr, let replacement else {
            throw GlobalShortcutError.registration(shortcut.displayText, status)
        }
        let previous = slot?.hotKey
        lastIdentifier = nextIdentifier
        slots[action] = Slot(
            shortcut: shortcut, keyCode: keyCode, hotKey: replacement, identifier: nextIdentifier)
        if let previous { UnregisterEventHotKey(previous) }
        if dismissTrackedMenu != nil { suspend(action) }
    }

    /// Unregisters the hotkey but keeps its slot, so that the open menu still recognizes the shortcut.
    private func suspend(_ action: GlobalShortcutAction) {
        if let hotKey = slots[action]?.hotKey { UnregisterEventHotKey(hotKey) }
        slots[action]?.hotKey = nil
    }

    func beginMenuTracking(dismiss: @escaping @MainActor () -> Void) {
        guard dismissTrackedMenu == nil else { return }
        // Menu tracking consumes keys before AppKit dispatch and holds Carbon hotkey events back until the menu closes.
        // A held event would block the keys after it and open Quick Track later.
        GlobalShortcutAction.allCases.forEach(suspend)
        dismissTrackedMenu = dismiss
        menuEventMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            let consumed = MainActor.assumeIsolated {
                guard let self, let action = self.trackedAction(for: event) else { return false }
                self.runTracked(action, isRepeat: event.isARepeat)
                return true
            }
            return consumed ? nil : event
        }
        let observer = CFRunLoopObserverCreateWithHandler(
            nil, CFRunLoopActivity.beforeSources.rawValue, true, 0
        ) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.consumeTrackedShortcut() }
        }
        if let observer {
            menuRunLoopObserver = observer
            CFRunLoopAddObserver(
                CFRunLoopGetMain(), observer,
                CFRunLoopMode(rawValue: RunLoop.Mode.eventTracking.rawValue as CFString))
        }
    }

    /// Leaves both shortcuts unregistered. The caller registers the saved shortcuts again.
    func endMenuTracking() {
        if let menuEventMonitor { NSEvent.removeMonitor(menuEventMonitor) }
        menuEventMonitor = nil
        if let menuRunLoopObserver {
            CFRunLoopRemoveObserver(
                CFRunLoopGetMain(), menuRunLoopObserver,
                CFRunLoopMode(rawValue: RunLoop.Mode.eventTracking.rawValue as CFString))
        }
        menuRunLoopObserver = nil
        dismissTrackedMenu = nil
    }

    /// The global shortcut that `event` presses while the menu is open.
    private func trackedAction(for event: NSEvent) -> GlobalShortcutAction? {
        guard dismissTrackedMenu != nil, event.type == .keyDown else { return nil }
        return slots.first { _, slot in
            UInt32(event.keyCode) == slot.keyCode
                && GlobalShortcut.Modifiers(event.modifierFlags) == slot.shortcut.modifiers
        }?.key
    }

    /// Open menu closes the open menu, but not while the key that opened it is still held. Quick Track does nothing,
    /// but the menu must not get its key, because Space chooses the highlighted item.
    private func runTracked(_ action: GlobalShortcutAction, isRepeat: Bool) {
        if action == .openMenu, !isRepeat { dismissTrackedMenu?() }
    }

    private func consumeTrackedShortcut() {
        guard !isConsumingTrackedShortcut else { return }
        isConsumingTrackedShortcut = true
        defer { isConsumingTrackedShortcut = false }
        let application = NSApplication.shared
        // Leave other keys and pointer events in their original queue order for the menu.
        while let head = application.nextEvent(
            matching: .any, until: .distantPast,
            inMode: .eventTracking, dequeue: false),
            let action = trackedAction(for: head),
            application.nextEvent(
                matching: .keyDown, until: .distantPast,
                inMode: .eventTracking, dequeue: true) != nil
        { runTracked(action, isRepeat: head.isARepeat) }
    }

    private func installHandler() throws {
        guard handler == nil else { return }
        var eventType = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed))
        let status = InstallEventHandler(
            GetEventDispatcherTarget(),
            { _, event, context in
                guard let event, let context else { return OSStatus(eventNotHandledErr) }
                var hotKeyID = EventHotKeyID()
                let status = GetEventParameter(
                    event, EventParamName(kEventParamDirectObject),
                    EventParamType(typeEventHotKeyID), nil,
                    MemoryLayout<EventHotKeyID>.size, nil, &hotKeyID)
                guard status == noErr else { return status }
                return MainActor.assumeIsolated {
                    let registration = Unmanaged<GlobalShortcutRegistration>
                        .fromOpaque(context).takeUnretainedValue()
                    guard hotKeyID.signature == GlobalShortcutRegistration.signature,
                        let action = registration.registeredAction(identifier: hotKeyID.id)
                    else { return OSStatus(eventNotHandledErr) }
                    if let shortcut = registration.slots[action]?.shortcut,
                        let recorder = NSApplication.shared.keyWindow?.firstResponder as? ShortcutRecorderButton,
                        recorder.captureRegisteredShortcut(shortcut)
                    {
                        return noErr
                    }
                    let triggeredID = hotKeyID.id
                    // Menu tracking starts a nested run loop. Return from Carbon before opening it.
                    RunLoop.main.perform(inModes: [.common]) { [weak registration] in
                        MainActor.assumeIsolated {
                            guard let registration,
                                registration.registeredAction(identifier: triggeredID) == action
                            else { return }
                            registration.actions[action]?()
                        }
                    }
                    return noErr
                }
            }, 1, &eventType, Unmanaged.passUnretained(self).toOpaque(), &handler)
        guard status == noErr else { throw GlobalShortcutError.handlerInstallation(status) }
    }

    private func registeredAction(identifier: UInt32) -> GlobalShortcutAction? {
        slots.first { $0.value.identifier == identifier && $0.value.hotKey != nil }?.key
    }

    private func carbonModifiers(_ modifiers: GlobalShortcut.Modifiers) -> UInt32 {
        var result: UInt32 = 0
        if modifiers.contains(.command) { result |= UInt32(cmdKey) }
        if modifiers.contains(.control) { result |= UInt32(controlKey) }
        if modifiers.contains(.option) { result |= UInt32(optionKey) }
        if modifiers.contains(.shift) { result |= UInt32(shiftKey) }
        return result
    }
}

private enum KeyboardLayoutKeyCode {
    static func find(for shortcut: GlobalShortcut) -> UInt32? {
        let sources = [
            TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
            TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(),
        ]
        for source in sources.compactMap({ $0 }) {
            guard let property = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else {
                continue
            }
            if let keyCode = withExtendedLifetime(
                source,
                {
                    find(for: shortcut, data: Unmanaged<CFData>.fromOpaque(property).takeUnretainedValue())
                })
            {
                return keyCode
            }
        }
        return nil
    }

    private static func find(for shortcut: GlobalShortcut, data: CFData) -> UInt32? {
        guard let bytes = CFDataGetBytePtr(data) else { return nil }
        let layout = UnsafeRawPointer(bytes).assumingMemoryBound(to: UCKeyboardLayout.self)
        let modifiers = shortcut.modifiers.contains(.shift) ? UInt32(shiftKey >> 8) : 0
        return withExtendedLifetime(data) {
            for keyCode in UInt16(0)..<128 {
                var deadKeyState: UInt32 = 0
                var characters = [UniChar](repeating: 0, count: 8)
                var count = 0
                let status = UCKeyTranslate(
                    layout, keyCode, UInt16(kUCKeyActionDisplay), modifiers,
                    UInt32(LMGetKbdType()),
                    OptionBits(1 << kUCKeyTranslateNoDeadKeysBit),
                    &deadKeyState, characters.count, &count, &characters)
                guard status == noErr, count > 0 else { continue }
                let key = String(utf16CodeUnits: characters, count: count).lowercased()
                if key == shortcut.key { return UInt32(keyCode) }
            }
            return nil
        }
    }
}
