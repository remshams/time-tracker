import QtQuick
import QtQuick.Layouts
import "../../src/Shared"
import "Fixture.js" as Fixture

// The sidebar's "Today" row: today's total and its split by task. It replaces the strip's
// Today column and the share bar under the strip, and it opens the day overview.
Item {
    id: root

    property bool selected: false
    readonly property var today: Fixture.days[Fixture.todayIndex]
    readonly property int total: Fixture.dayMinutes(today)

    implicitHeight: OverviewTokens.size.destinationRowHeight

    Rectangle {
        anchors.fill: parent
        anchors.leftMargin: Tokens.spacing.small
        anchors.rightMargin: Tokens.spacing.small
        radius: Math.min(Tokens.radius.small, theme.radius)
        color: root.selected ? theme.selection : "transparent"
    }
    Rectangle {
        visible: root.selected
        x: Tokens.spacing.small
        width: Tokens.border.focus
        height: parent.height
        color: theme.accent
    }

    ColumnLayout {
        anchors.fill: parent
        anchors.leftMargin: Tokens.spacing.large
        anchors.rightMargin: Tokens.spacing.large
        anchors.topMargin: Tokens.spacing.medium
        anchors.bottomMargin: Tokens.spacing.medium
        spacing: Tokens.spacing.small

        RowLayout {
            Layout.fillWidth: true
            spacing: Tokens.spacing.small
            Txt {
                text: qsTr("Today")
                font.pixelSize: Tokens.text.title
                font.bold: root.selected
            }
            Txt {
                text: "o"
                font.pixelSize: Tokens.text.caption
                font.bold: true
                color: theme.accent
            }
            Item {
                Layout.fillWidth: true
            }
            Duration {
                seconds: root.total * 60
                pixelSize: Tokens.text.title
            }
        }

        // Today's split by task, largest share first, like the share bar it replaces.
        Item {
            Layout.fillWidth: true
            Layout.preferredHeight: Tokens.size.barHeight
            Rectangle {
                anchors.fill: parent
                color: theme.line
                opacity: Tokens.emphasis.shareTrack
            }
            Row {
                anchors.fill: parent
                spacing: Tokens.border.hairline
                Repeater {
                    model: Fixture.totalsByTask(root.today)
                    Rectangle {
                        required property var modelData
                        height: parent.height
                        width: (parent.width - Tokens.border.hairline * 2) * modelData.minutes / root.total
                        color: theme.taskColor(Fixture.tasks[modelData.task].color)
                    }
                }
            }
        }
    }
}
