import Foundation

/// A short confirmation, such as "Copied Code review.". Each one gets a new ID, so the same text shows again.
public struct Toast: Equatable, Sendable {
    public let id: Int
    public let text: String
}

/// The toast a store shows. A new toast replaces the current one, and dismissing an older toast leaves the newer one.
/// The app's toast presenter hides the current toast after a few seconds. Stores assign the returned values through
/// `ChangeGuardedStore.set`, so dismissing or clearing an absent toast redraws nothing.
public struct Toasts: Equatable, Sendable {
    public private(set) var current: Toast?
    private var shown = 0

    func showing(_ text: String) -> Toasts {
        var next = self
        next.shown += 1
        next.current = Toast(id: next.shown, text: text)
        return next
    }

    func dismissing(_ toast: Toast) -> Toasts {
        current == toast ? cleared() : self
    }

    func cleared() -> Toasts {
        var next = self
        next.current = nil
        return next
    }
}
