import SwiftUI

/// Why a panel's content failed to load or may be out of date, with a button that loads it again when `retry` is set.
/// A panel shows it above, or instead of, its content.
struct ErrorBanner: View {
    let message: String
    /// The accessibility identifier of the message text, which UI tests read.
    let identifier: String
    let retryIdentifier: String
    let retry: (() -> Void)?

    var body: some View {
        HStack(spacing: Spacing.medium) {
            Label {
                Text(message).textSelection(.enabled)
                    .accessibilityIdentifier(identifier)
            } icon: {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(ColorRole.error)
            }
            Spacer(minLength: Spacing.small)
            if let retry {
                Button("Retry", action: retry)
                    .accessibilityIdentifier(retryIdentifier)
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
