import SwiftUI

/// A short confirmation in a capsule, such as "Copied Code review.". The owner shows it and hides it after
/// `ToastView.duration`.
struct ToastView: View {
    let text: String

    /// How long a toast stays.
    static let duration: Duration = .seconds(3)

    var body: some View {
        HStack(spacing: Spacing.small) {
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(ColorRole.complete)
                .accessibilityHidden(true)
            Text(text)
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .font(TextRole.detail)
        .padding(.horizontal, Spacing.large)
        .padding(.vertical, Spacing.small)
        .glassEffect(.regular, in: .capsule)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.updatesFrequently)
        .accessibilityIdentifier("toast")
        .onAppear { AccessibilityNotification.Announcement(text).post() }
    }
}
