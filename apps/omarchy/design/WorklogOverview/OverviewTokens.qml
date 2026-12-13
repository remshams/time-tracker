pragma Singleton
import QtQuick

// The values the day overview needs that Tokens.qml doesn't have yet. Wiring the overview
// into the app would move them into src/Shared/Tokens.qml.
QtObject {
    readonly property QtObject emphasis: QtObject {
        // The task color behind a worklog block.
        readonly property real blockTint: 0.16
        readonly property real blockTintDark: 0.22
        // The stripes over the running worklog.
        readonly property real hatch: 0.3
        // The hour lines behind the blocks.
        readonly property real grid: 0.55
        // The band that stands in for a long empty stretch, such as a night.
        readonly property real fold: 0.3
    }

    readonly property QtObject size: QtObject {
        readonly property int destinationRowHeight: 62
        readonly property int weekCellHeight: 44
        readonly property int compactWeekCellHeight: 34
        readonly property int hourColumnWidth: 52
        readonly property int summaryWidth: 264
        readonly property int foldHeight: 40
        // Below this height a block shows its name, times and duration on one line.
        readonly property int twoLineBlockHeight: 38
        // Below this height a gap shows no label.
        readonly property int labelledGapHeight: 16
        readonly property int hatchPitch: 8
        readonly property int dash: 3
        readonly property int actionKeyWidth: 28
        // Below this width the detail drops the right column and shows the totals in one line.
        readonly property int compactDetailWidth: 640
        readonly property int legendNameWidth: 80
    }

    // Pixels per minute on the timeline. The overview fits the worked hours between these.
    readonly property real minuteHeightMin: 0.7
    readonly property real minuteHeightMax: 1.6
    // A gap at least this long folds into a band, in minutes.
    readonly property int foldMinutes: 240
    // Gaps shorter than this don't show, in minutes.
    readonly property int minimumGapMinutes: 5
}
