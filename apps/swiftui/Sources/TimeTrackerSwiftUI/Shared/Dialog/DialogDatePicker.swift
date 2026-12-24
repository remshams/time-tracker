import AppKit
import SwiftUI

/// The date and time field of a dialog. Return confirms the dialog with the date that the field shows; macOS would open
/// the calendar instead, which a click still does.
struct DialogDatePicker: View {
    let title: String
    @Binding var selection: Date
    /// Whether the field may show a time that `selection` doesn't have yet. The dialog's button must be enabled then,
    /// so that a click takes the time over.
    @Binding var hasPendingInput: Bool
    let submit: () -> Void

    var body: some View {
        DatePicker(title, selection: $selection, displayedComponents: [.date, .hourAndMinute])
            .labelsHidden()
            // "\u{3}" is the Enter key of the number pad.
            .onKeyPress(keys: [.return, "\u{3}"]) { press in
                // A held key must not confirm a dialog that it just opened.
                if press.phase == .down { submit() }
                return .handled
            }
            // "\u{7F}" is the Backspace key and "\u{F728}" the forward delete key.
            .onKeyPress(characters: .decimalDigits.union(CharacterSet(charactersIn: "\u{7F}\u{F728}"))) { _ in
                hasPendingInput = true
                return .ignored
            }
            .onChange(of: selection) { hasPendingInput = false }
    }

    /// Takes over what was typed into a date field that has the focus. The field shows a typed digit at once but keeps
    /// it to itself for up to a second, in case another one follows, and a deleted digit until it loses the focus. So
    /// this takes the focus away and gives it back. Call it before a button or Return reads the date.
    static func commitPendingInput() {
        guard let window = NSApp.keyWindow, let field = window.firstResponder as? NSDatePicker else { return }
        window.makeFirstResponder(nil)
        window.makeFirstResponder(field)
    }
}
