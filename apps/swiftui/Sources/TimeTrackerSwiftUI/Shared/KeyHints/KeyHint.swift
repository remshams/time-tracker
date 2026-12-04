import SwiftUI

/// A key and what it does, in a footer of key hints such as Quick Track's or today's notes'. The footer sets the font
/// and the color.
struct KeyHint: View {
    let key: String
    let action: String

    var body: some View {
        HStack(spacing: Spacing.xSmall) {
            Text(key).font(TextRole.captionEmphasis)
            Text(action)
        }
    }
}
