import CoreGraphics

/// The layout values of the day overview that the design tokens don't cover. `check-native-layout.sh` compiles this
/// file on its own to check that the window's default and minimum sizes land on either side of `compactWidth`.
enum DayOverviewMetrics {
    /// Below this detail width the totals move from their column to a line under the day strip.
    static let compactWidth: CGFloat = 640
    static let totalsColumn: CGFloat = 248
    /// The height of the bars that split a day chip's or a task total's time.
    static let shareBar: CGFloat = 4
}
