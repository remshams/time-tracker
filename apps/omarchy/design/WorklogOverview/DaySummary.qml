import QtQuick
import QtQuick.Layouts
import "../../src/Shared"
import "Fixture.js" as Fixture
import "TimelineLayout.js" as TimelineLayout

// The right column with no worklog selected: the day's time per task with its share, and
// when the day started and ended.
Item {
    id: root

    property var day
    property int dayIndex
    readonly property int total: Fixture.dayMinutes(day)
    readonly property var layout: TimelineLayout.compute(day, 0, OverviewTokens)
    readonly property string previousShort: Fixture.days[Math.max(0, dayIndex - 1)].short

    ColumnLayout {
        anchors.fill: parent
        anchors.margins: Tokens.spacing.large
        anchors.topMargin: Tokens.spacing.large
        spacing: Tokens.spacing.medium

        Txt {
            text: qsTr("By task")
            font.bold: true
        }

        Repeater {
            model: Fixture.totalsByTask(root.day)
            ColumnLayout {
                id: total
                required property var modelData
                readonly property var task: Fixture.tasks[modelData.task]
                readonly property bool running: root.dayIndex === Fixture.todayIndex && modelData.task === "t1"
                Layout.fillWidth: true
                spacing: Tokens.spacing.xSmall

                RowLayout {
                    Layout.fillWidth: true
                    spacing: Tokens.spacing.small
                    TaskDot {
                        dotColor: theme.taskColor(total.task.color)
                        size: total.running ? Tokens.size.runningDot : Tokens.size.dot
                    }
                    Txt {
                        Layout.fillWidth: true
                        text: total.task.name
                        font.bold: total.running
                    }
                    Duration {
                        seconds: total.modelData.minutes * 60
                    }
                }
                Item {
                    Layout.fillWidth: true
                    Layout.leftMargin: Tokens.size.runningDot + Tokens.spacing.small
                    Layout.preferredHeight: Tokens.size.shareBarHeight
                    Rectangle {
                        anchors.fill: parent
                        color: theme.line
                        opacity: Tokens.emphasis.track
                    }
                    Rectangle {
                        height: parent.height
                        width: parent.width * total.modelData.minutes / root.total
                        color: theme.taskColor(total.task.color)
                    }
                }
            }
        }

        Rectangle {
            Layout.fillWidth: true
            Layout.topMargin: Tokens.spacing.small
            Layout.preferredHeight: Tokens.border.hairline
            color: theme.line
        }

        GridLayout {
            Layout.fillWidth: true
            columns: 2
            columnSpacing: Tokens.spacing.medium
            rowSpacing: Tokens.spacing.small

            Txt {
                text: qsTr("Started")
                level: 1
            }
            Txt {
                Layout.fillWidth: true
                text: Fixture.moment(root.layout.firstStart, root.previousShort)
            }
            Txt {
                text: qsTr("Ended")
                level: 1
            }
            Txt {
                Layout.fillWidth: true
                text: root.layout.lastEnd === null ? qsTr("Still running") : Fixture.clock(root.layout.lastEnd)
            }
            Txt {
                text: qsTr("Untracked")
                level: 1
            }
            Txt {
                Layout.fillWidth: true
                text: Fixture.span(root.layout.untracked)
            }
            Txt {
                text: qsTr("Worklogs")
                level: 1
            }
            Txt {
                Layout.fillWidth: true
                text: root.day.entries.length
            }
        }

        Item {
            Layout.fillHeight: true
        }

        Txt {
            Layout.fillWidth: true
            text: qsTr("l or a click selects a worklog. A double-click edits its times.")
            wrapMode: Text.Wrap
            font.pixelSize: Tokens.text.caption
            level: 2
        }
    }
}
