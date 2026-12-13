import QtQuick
import "../../src/Shared"
import "Fixture.js" as Fixture
import "TimelineLayout.js" as TimelineLayout

// One day as a calendar column fitted to the worked hours. Worklogs are tinted blocks, gaps
// are dashed boxes, a night folds into a band, and today's running worklog ends at a "now"
// line. When the day doesn't fit at the smallest scale the column scrolls, and today opens
// at the current time.
Item {
    id: root

    property var day
    property string previousShort
    property bool isToday: false
    property string selectedId
    property int rightMargin: Tokens.spacing.xLarge
    readonly property int hourColumn: OverviewTokens.size.hourColumnWidth
    readonly property int padding: Tokens.spacing.medium
    readonly property var layout: TimelineLayout.compute(day, height - 2 * padding, OverviewTokens)
    readonly property real nowY: isToday ? layout.y(Fixture.now) : -1
    readonly property color runningColor: theme.taskColor(Fixture.tasks.t1.color)

    clip: true

    Flickable {
        id: flick
        anchors.fill: parent
        contentHeight: root.layout.height + 2 * root.padding
        boundsBehavior: Flickable.StopAtBounds
        contentY: root.isToday ? Math.max(0, contentHeight - height) : 0

        Item {
            id: canvas
            y: root.padding
            width: flick.width
            height: root.layout.height

            // Hour lines and labels.
            Repeater {
                model: root.layout.hours
                Item {
                    required property var modelData
                    y: modelData.y
                    width: canvas.width
                    Rectangle {
                        x: root.hourColumn
                        width: canvas.width - root.hourColumn - root.rightMargin
                        height: Tokens.border.hairline
                        color: theme.line
                        opacity: OverviewTokens.emphasis.grid
                    }
                    Txt {
                        // The "now" label takes the place of an hour label it would touch.
                        visible: root.nowY < 0 || Math.abs(parent.modelData.y - root.nowY) > Tokens.text.caption + Tokens.spacing.xSmall
                        width: root.hourColumn - Tokens.spacing.small
                        y: -height / 2
                        horizontalAlignment: Text.AlignRight
                        text: Fixture.clock(parent.modelData.minutes)
                        font.pixelSize: Tokens.text.caption
                        level: 2
                    }
                }
            }

            // A long empty stretch, such as a night, folds into a band.
            Repeater {
                model: root.layout.folds
                Item {
                    required property var modelData
                    x: root.hourColumn + Tokens.spacing.small
                    y: modelData.y + Tokens.spacing.xSmall
                    width: canvas.width - x - root.rightMargin
                    height: modelData.height - 2 * Tokens.spacing.xSmall
                    Rectangle {
                        anchors.fill: parent
                        radius: Math.min(Tokens.radius.small, theme.radius)
                        color: theme.line
                        opacity: OverviewTokens.emphasis.fold
                    }
                    DashedLine {
                        width: parent.width
                    }
                    DashedLine {
                        width: parent.width
                        anchors.bottom: parent.bottom
                    }
                    Txt {
                        x: -parent.x
                        width: root.hourColumn - Tokens.spacing.small
                        height: parent.height
                        horizontalAlignment: Text.AlignRight
                        text: "⋮"
                        level: 2
                    }
                    Txt {
                        anchors.centerIn: parent
                        text: qsTr("%1 untracked overnight").arg(Fixture.span(parent.modelData.end - parent.modelData.start))
                        font.pixelSize: Tokens.text.caption
                        level: 1
                    }
                }
            }

            Repeater {
                model: root.layout.gaps
                DashedBox {
                    required property var modelData
                    x: root.hourColumn + Tokens.spacing.small
                    y: modelData.y + Tokens.border.focus
                    width: canvas.width - root.hourColumn - Tokens.spacing.small - root.rightMargin
                    height: modelData.height - 2 * Tokens.border.focus
                    Txt {
                        anchors.centerIn: parent
                        visible: parent.height >= OverviewTokens.size.labelledGapHeight
                        text: qsTr("%1 untracked").arg(Fixture.span(parent.modelData.end - parent.modelData.start))
                        font.pixelSize: Tokens.text.caption
                        level: 2
                    }
                }
            }

            Repeater {
                model: root.layout.entries
                WorklogBlock {
                    required property var modelData
                    entry: modelData
                    previousShort: root.previousShort
                    selected: modelData.id === root.selectedId
                    x: root.hourColumn + Tokens.spacing.small
                    y: modelData.y
                    width: canvas.width - root.hourColumn - Tokens.spacing.small - root.rightMargin
                    // A hairline between touching blocks keeps them apart.
                    height: modelData.height - Tokens.border.hairline
                }
            }

            // Today's "now" line in the running task's color, with the time in the hour column.
            Item {
                visible: root.isToday
                y: root.nowY
                width: canvas.width
                Rectangle {
                    x: root.hourColumn - Tokens.spacing.xSmall
                    y: -height / 2
                    width: canvas.width - x - root.rightMargin + Tokens.spacing.xSmall
                    height: Tokens.border.focus
                    color: root.runningColor
                }
                Txt {
                    width: root.hourColumn - Tokens.spacing.small
                    y: -height / 2
                    horizontalAlignment: Text.AlignRight
                    text: Fixture.clock(Fixture.now)
                    font.pixelSize: Tokens.text.caption
                    font.bold: true
                    color: root.runningColor
                }
            }
        }
    }

    // Shows that the column scrolls, like the task list's scroll bar.
    Rectangle {
        visible: flick.contentHeight > flick.height
        anchors.right: parent.right
        anchors.rightMargin: Tokens.spacing.xxSmall
        y: flick.visibleArea.yPosition * flick.height
        width: Tokens.spacing.xSmall
        height: flick.visibleArea.heightRatio * flick.height
        radius: width / 2
        color: theme.line
    }
}
