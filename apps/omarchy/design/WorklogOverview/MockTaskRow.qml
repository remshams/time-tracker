import QtQuick
import QtQuick.Layouts
import "../../src/Shared"
import "Fixture.js" as Fixture

// src/App/TaskRowDelegate.qml with fixture values. No row is selected while the overview is.
Item {
    id: row

    property string taskId
    readonly property var task: Fixture.tasks[taskId]
    readonly property bool running: taskId === "t1"
    readonly property color taskColor: theme.taskColor(task.color)
    readonly property int todayMinutes: Fixture.todayMinutesFor(taskId)

    implicitHeight: Tokens.size.taskRowHeight

    RowLayout {
        anchors.fill: parent
        anchors.leftMargin: Tokens.spacing.large
        anchors.rightMargin: Tokens.spacing.large
        spacing: Tokens.spacing.medium

        TaskDot {
            dotColor: row.taskColor
            filled: row.todayMinutes > 0
            size: row.running ? Tokens.size.runningDot : Tokens.size.dot
        }
        ColumnLayout {
            Layout.fillWidth: true
            spacing: Tokens.spacing.xxSmall
            Txt {
                Layout.fillWidth: true
                text: row.task.name
                font.bold: row.running
            }
            Txt {
                Layout.fillWidth: true
                text: row.task.lastWorked
                font.pixelSize: Tokens.text.caption
                color: row.running ? row.taskColor : theme.textFaint
            }
        }
        Duration {
            visible: row.todayMinutes > 0
            seconds: row.todayMinutes * 60
            color: row.running ? theme.text : theme.textDim
        }
    }
}
