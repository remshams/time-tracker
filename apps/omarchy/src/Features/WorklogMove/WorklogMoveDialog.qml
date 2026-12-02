import QtQuick
import QtQuick.Layouts
import "../../Shared"

// Moves one worklog to another task. The search field keeps the keyboard: typing
// narrows the list, Up and Down choose, Return moves and Escape cancels.
TrackerDialog {
    id: root

    function openFor(worklogId) {
        if (worklogMove.begin(worklogId))
            root.open()
    }

    title: qsTr("Move to task")
    primaryText: qsTr("Move")
    primaryEnabled: worklogMove.canMove
    busy: worklogMove.pending
    error: worklogMove.error

    onAccepted: worklogMove.move()
    onCancelled: worklogMove.cancel()
    onOpened: picker.focusSearch()

    Connections {
        target: worklogMove
        function onMoved() {
            root.close()
        }
    }

    RowLayout {
        Layout.fillWidth: true
        spacing: Tokens.spacing.small
        TaskDot {
            dotColor: theme.taskColor(catalog.colorNameOf(worklogMove.sourceTaskId))
        }
        Txt {
            Layout.fillWidth: true
            text: worklogMove.running ? qsTr("%1, %2 to now").arg((catalog.names[worklogMove.sourceTaskId] ?? "")).arg(format.clockTime(worklogMove.start)) : qsTr("%1, %2 to %3").arg((catalog.names[worklogMove.sourceTaskId] ?? "")).arg(format.clockTime(worklogMove.start)).arg(format.clockTime(worklogMove.end))
            font.bold: true
        }
    }

    DestinationPicker {
        id: picker
        Layout.fillWidth: true
        destination: worklogMove.destination
        onChosen: root.accept()
    }
}
