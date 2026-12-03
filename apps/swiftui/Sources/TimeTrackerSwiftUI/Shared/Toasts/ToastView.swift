import SwiftUI
import TrackerClient

/// A short confirmation in a capsule, such as "Copied Code review.". `ToastPresenter` shows it and hides it after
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
    }
}

/// Shows a store's current toast, announces it and dismisses it after `ToastView.duration`. A newer toast is announced
/// again and restarts the wait, also when it replaces a visible one with the same text.
struct ToastPresenter: View {
    let toast: Toast?
    let dismiss: (Toast) -> Void

    var body: some View {
        Group {
            if let toast {
                ToastView(text: toast.text)
                    .transition(.opacity)
                    .task(id: toast.id) {
                        AccessibilityNotification.Announcement(toast.text).post()
                        try? await Task.sleep(for: ToastView.duration)
                        dismiss(toast)
                    }
            }
        }
        .animation(Motion.standard, value: toast)
    }
}
