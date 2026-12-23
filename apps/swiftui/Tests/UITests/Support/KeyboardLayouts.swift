import Carbon
import XCTest

@MainActor
enum KeyboardLayout: String, CaseIterable {
    case us = "com.apple.keylayout.US"
    case german = "com.apple.keylayout.German"

    static var selectedID: String? {
        TISCopyCurrentKeyboardInputSource().flatMap { id(of: $0.takeRetainedValue()) }
    }

    static func source(id: String, includeAllInstalled: Bool = true) -> TISInputSource? {
        let filter = [kTISPropertyInputSourceID as String: id] as CFDictionary
        let sources = TISCreateInputSourceList(filter, includeAllInstalled)?.takeRetainedValue() as? [TISInputSource]
        return sources?.first
    }

    private static func id(of source: TISInputSource) -> String? {
        TISGetInputSourceProperty(source, kTISPropertyInputSourceID).map {
            Unmanaged<CFString>.fromOpaque($0).takeUnretainedValue() as String
        }
    }
}

@MainActor
extension TrackerUITestCase {
    /// Restores the selected and the enabled input sources of this Mac when the test ends, also after a failure.
    /// Call it before the first `selectKeyboardLayout`.
    func restoreKeyboardLayoutsAfterTest() throws {
        let selected = try XCTUnwrap(KeyboardLayout.selectedID)
        let disabled = KeyboardLayout.allCases.filter {
            KeyboardLayout.source(id: $0.rawValue, includeAllInstalled: false) == nil
        }
        addTeardownBlock { @MainActor in
            let original = try XCTUnwrap(KeyboardLayout.source(id: selected))
            XCTAssertEqual(TISSelectInputSource(original), noErr, "The original input source \(selected) comes back.")
            for layout in disabled {
                guard let source = KeyboardLayout.source(id: layout.rawValue, includeAllInstalled: false) else {
                    continue
                }
                XCTAssertEqual(TISDisableInputSource(source), noErr, "\(layout.rawValue) is disabled again.")
            }
        }
    }

    func selectKeyboardLayout(_ layout: KeyboardLayout) throws {
        let source = try XCTUnwrap(KeyboardLayout.source(id: layout.rawValue), "\(layout.rawValue) is not installed.")
        XCTAssertEqual(TISEnableInputSource(source), noErr)
        XCTAssertEqual(TISSelectInputSource(source), noErr)
        waitUntil("macOS selects \(layout.rawValue)") { KeyboardLayout.selectedID == layout.rawValue }
    }
}
