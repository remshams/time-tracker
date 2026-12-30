import SwiftUI

/// The dialog that names a task or a project. `fields` go below the name.
struct TaskNameSheet<Fields: View>: View {
    let title: String
    let message: String
    let systemImage: String
    var tint = DialogTint.accent
    var footer: String? = nil
    var fieldTitle = "Task name"
    /// Prefixes the accessibility identifiers.
    var identifier = "task-name"
    /// Shows the name without letting the user change it.
    var isNameFixed = false
    @Binding var name: String
    let actionTitle: String
    let progressTitle: String
    let isSubmitting: Bool
    let canSubmit: Bool
    let error: String?
    /// Whether the name takes the focus after a failed save. A button that has it loses it while it is disabled.
    let focusesNameAfterError: Bool
    let cancel: () -> Void
    let submit: () -> Void
    @ViewBuilder let fields: Fields
    @FocusState private var nameFocused: Bool

    var body: some View {
        DialogSheet(
            title: title, message: message, systemImage: systemImage, tint: tint, error: error,
            errorIdentifier: "\(identifier).error", isSubmitting: isSubmitting
        ) {
            DialogSection(field: $nameFocused) {
                TextField(fieldTitle, text: $name, prompt: Text(fieldTitle))
                    .textFieldStyle(.plain)
                    .font(TextRole.body)
                    .disableAutocorrection(true)
                    .focused($nameFocused)
                    .accessibilityIdentifier("\(identifier).input")
                    .disabled(isNameFixed)
            } footer: {
                if let footer { Text(footer) }
            }
            fields
        } status: {
            DelayedProgressIndicator(
                isBusy: isSubmitting, title: progressTitle,
                identifier: "\(identifier).progress")
        } actions: {
            Button("Cancel", action: cancel)
                .accessibilityIdentifier("\(identifier).cancel")
                .keyboardShortcut(.cancelAction)
                .disabled(isSubmitting)
            Button(actionTitle, action: submit)
                .accessibilityIdentifier("\(identifier).submit")
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .disabled(!canSubmit)
        }
        .onAppear { nameFocused = true }
        .onChange(of: focusesNameAfterError) { if focusesNameAfterError { nameFocused = true } }
    }
}
