import SwiftUI

/// Why a panel's content failed to load or may be out of date, with a button that loads it again when `retry` is set.
/// A panel shows it above, or instead of, its content.
struct ErrorBanner: View {
    let message: String
    /// The prefix of the accessibility identifiers that UI tests read: `<identifier>.error` for the message and
    /// `<identifier>.retry` for the button.
    let identifier: String
    let retry: (() -> Void)?

    var body: some View {
        HStack(spacing: Spacing.medium) {
            Label {
                Text(message).textSelection(.enabled)
                    .accessibilityIdentifier("\(identifier).error")
            } icon: {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(ColorRole.error)
            }
            Spacer(minLength: Spacing.small)
            if let retry {
                Button("Retry", action: retry)
                    .accessibilityIdentifier("\(identifier).retry")
            }
        }
        .font(TextRole.detail)
        .padding(Spacing.medium)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: CornerRadius.medium))
        .overlay {
            RoundedRectangle(cornerRadius: CornerRadius.medium)
                .stroke(.quaternary, lineWidth: BorderWidth.hairline)
        }
    }
}
