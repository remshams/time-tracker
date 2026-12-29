import SwiftUI

/// Reports a text's full width up to `readableWidth`, so `ViewThatFits` accepts a long name that it can shorten, and
/// gives the text all the width there is. It keeps the text's baseline.
struct ShortenedToFit: Layout {
    let readableWidth: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let text = subviews.first else { return .zero }
        let full = text.sizeThatFits(.unspecified)
        let least = min(full.width, readableWidth)
        guard let width = proposal.width else { return CGSize(width: least, height: full.height) }
        return text.sizeThatFits(ProposedViewSize(width: max(width, least), height: proposal.height))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }

    func explicitAlignment(
        of guide: VerticalAlignment, in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
    ) -> CGFloat? {
        subviews.first?.dimensions(in: ProposedViewSize(bounds.size))[guide]
    }
}
