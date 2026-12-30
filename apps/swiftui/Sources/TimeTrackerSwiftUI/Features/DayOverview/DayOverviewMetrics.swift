import CoreGraphics

/// The layout values of the day overview that the design tokens don't cover. `check-native-layout.sh` compiles this
/// file on its own to check that the window's default and minimum sizes land on either side of `compactWidth`.
enum DayOverviewMetrics {
    /// Below this detail width the totals move from their column to a line under the day strip.
    static let compactWidth: CGFloat = 640
    static let totalsColumn: CGFloat = 248
    /// The height of the bars that split a day chip's or a task total's time.
    static let shareBar: CGFloat = 4
    /// The height of the bar that splits a project's time by task.
    static let projectBar: CGFloat = 6
    /// The scale of the marks of a project's tasks, which are smaller than its bar's line.
    static let projectTaskMark = 0.8
    /// The dots that stand for a project's tasks in the narrow totals, which has no room for more.
    static let compactDots = 3
    static let compactDotOverlap: CGFloat = 4
    /// A longer name of a task or project in the narrow totals keeps at least this width, about eight letters. Three
    /// tasks still fit the smallest window.
    static let compactName: CGFloat = 56
}
