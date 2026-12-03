import Foundation

/// A short confirmation, such as "Copied Code review.". Each one gets a new ID, so the same text shows again.
public struct Toast: Equatable, Sendable {
    public let id: Int
    public let text: String
}

/// The toast a store shows. A new toast replaces the current one, and dismissing an older toast leaves the newer one.
/// The app's toast presenter hides the current toast after a few seconds.
public struct Toasts: Equatable, Sendable {
    public private(set) var current: Toast?
    private var shown = 0

    mutating func show(_ text: String) {
        shown += 1
        current = Toast(id: shown, text: text)
    }

    mutating func dismiss(_ toast: Toast) {
        if current == toast { current = nil }
    }

    mutating func clear() {
        current = nil
    }
}
