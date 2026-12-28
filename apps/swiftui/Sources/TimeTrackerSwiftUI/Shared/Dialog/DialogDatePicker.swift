import AppKit
import SwiftUI

/// The date and time field of a dialog. Return confirms the dialog with the date that the field shows; macOS would open
/// the calendar instead, which a click still does.
struct DialogDatePicker: View {
    /// Longer than the second in which macOS waits for another digit.
    private static let digitPause = Duration.seconds(2)

    let title: String
    @Binding var selection: Date
    /// The last typed digit while the field may show a time that `selection` doesn't have yet, otherwise `nil`. The
    /// dialog's button must be enabled then, so that a click takes the time over.
    @Binding var pendingInput: UUID?
    let submit: () -> Void
    @State private var lastDigit: ContinuousClock.Instant?
    /// The last deletion, unless a digit followed it.
    @State private var deletion: UUID?

    var body: some View {
        DatePicker(title, selection: $selection, displayedComponents: [.date, .hourAndMinute])
            .labelsHidden()
            // "\u{3}" is the Enter key of the number pad.
            .onKeyPress(keys: [.return, "\u{3}"]) { press in
                // A held key must not confirm a dialog that it just opened.
                if press.phase == .down { submit() }
                return .handled
            }
            .onKeyPress(characters: .decimalDigits) { _ in
                let input = UUID()
                pendingInput = input
                lastDigit = .now
                deletion = nil
                // macOS doesn't tell when the digits give the same time again.
                Task {
                    try? await Task.sleep(for: Self.digitPause)
                    if pendingInput == input { pendingInput = nil }
                }
                return .ignored
            }
            // "\u{7F}" is the Backspace key and "\u{F728}" the forward delete key.
            .onKeyPress(characters: CharacterSet(charactersIn: "\u{7F}\u{F728}")) { _ in
                let key = UUID()
                deletion = key
                let field = Self.focusedField
                // The field handles the key first. For about a second after a digit, macOS still waits for the next one
                // or ignores what follows a complete number. Reading the time would end that early and misread the
                // next digit.
                Task {
                    if let lastDigit { try? await Task.sleep(until: lastDigit + Self.digitPause) }
                    guard deletion == key, let field, field === Self.focusedField else { return }
                    Self.passOnDeletion(in: field)
                }
                return .ignored
            }
            .onChange(of: selection) { pendingInput = nil }
    }

    /// Takes over what was typed into a date field that has the focus. The field shows a typed digit at once but keeps
    /// it to itself for up to a second, in case another one follows, and a deleted digit until it loses the focus. Call
    /// this before a button or Return reads the date.
    static func commitPendingInput() {
        if let focusedField { commit(focusedField) }
    }

    private static var focusedField: NSDatePicker? { NSApp.keyWindow?.firstResponder as? NSDatePicker }

    /// Takes the focus away and gives it back. The same part of the date stays selected.
    private static func commit(_ field: NSDatePicker) {
        guard let window = field.window else { return }
        window.makeFirstResponder(nil)
        window.makeFirstResponder(field)
    }

    /// Passes on the time that the field shows after a deletion, so that the dialog previews what it would store.
    ///
    /// This must not end the number: when Backspace turns 47 into 4, a 5 still gives 45, however late it comes. So it
    /// puts the old time back and deletes the digits again. The number of deletions that gives the same time also
    /// restores the digits that are left.
    ///
    /// A year is only passed on once it is complete. No time in the year 202 can be stored, and 29 February would
    /// become 28 February in it.
    private static func passOnDeletion(in field: NSDatePicker) {
        // The dialog must not see the times in between.
        let action = field.action
        field.action = nil
        defer { field.action = action }

        let old = field.dateValue
        commit(field)
        let shown = field.dateValue
        guard shown != old else { return }

        let calendar = field.calendar ?? .current
        let year = calendar.component(.year, from: shown)
        let deletesYear = year != calendar.component(.year, from: old)
        // Only a year has three digits left to delete.
        let deletions = (1...3).first { count in
            field.dateValue = old
            deleteDigits(count, in: field)
            commit(field)
            return field.dateValue == shown
        }
        field.dateValue = old
        if let deletions {
            deleteDigits(deletions, in: field)
        } else if deletesYear {
            // Digits typed before the deletion have replaced the old year. Without the deleted digit, macOS would end
            // the number after a second. At most two digits are left here.
            press("\(year)0", in: field)
            deleteDigits(1, in: field)
        }
        guard !deletesYear else { return }
        field.dateValue = shown
        field.sendAction(action, to: field.target)
    }

    private static func deleteDigits(_ count: Int, in field: NSDatePicker) {
        press(String(repeating: "\u{7F}", count: count), in: field)
    }

    /// Types digits and Backspaces into the field.
    private static func press(_ keys: String, in field: NSDatePicker) {
        for key in keys {
            // The field reads the character and ignores the key code.
            let event = NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: field.window?.windowNumber ?? 0, context: nil, characters: String(key),
                charactersIgnoringModifiers: String(key), isARepeat: false, keyCode: 0)
            if let event { field.keyDown(with: event) }
        }
    }
}
