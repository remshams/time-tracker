import QtQuick
import QtQuick.Controls
import QtQuick.Controls.Material
import QtQuick.Layouts
import "../../Shared"
import "../WorklogMove"

// Splits one worklog into two adjacent halves at a time inside it, with a preview of both,
// and can move one half to another task. The time field has the keyboard when the dialog
// opens. Return splits and Escape cancels.
TrackerDialog {
    id: root

    // One half in the preview: its task, times and duration.
    component HalfRow: RowLayout {
        id: half

        required property string label
        required property string taskId
        required property string range
        required property var seconds
        readonly property string taskName: catalog.names[half.taskId] ?? qsTr("Choose a task")

        Layout.fillWidth: true
        spacing: Tokens.spacing.small

        Accessible.role: Accessible.StaticText
        Accessible.name: qsTr("%1 half: %2, %3, %4").arg(half.label).arg(half.taskName).arg(half.range).arg(format.duration(half.seconds))

        Txt {
            Layout.preferredWidth: Tokens.size.splitHalfLabelWidth
            text: half.label
            level: 1
        }
        TaskDot {
            visible: half.taskId.length > 0
            dotColor: theme.taskColor(catalog.colorNameOf(half.taskId))
        }
        Txt {
            Layout.fillWidth: true
            text: half.taskName
        }
        Txt {
            text: half.range
        }
        Duration {
            seconds: half.seconds
            bold: true
        }
    }

    // Which half moves. The two choices exclude each other.
    component HalfChoice: RadioButton {
        required property string value

        checked: worklogSplit.movedHalf === value
        font.family: theme.fontFamily
        font.pixelSize: Tokens.text.body
        Material.accent: theme.accent
        Material.foreground: theme.text
        onToggled: if (checked) worklogSplit.movedHalf = value
    }

    function openFor(worklogId) {
        if (worklogSplit.begin(worklogId))
            root.open()
    }

    title: qsTr("Split worklog")
    primaryText: qsTr("Split")
    primaryEnabled: worklogSplit.canSplit
    busy: worklogSplit.pending
    // A failed task search only matters while a half moves.
    error: worklogSplit.error.length > 0 ? worklogSplit.error : worklogSplit.moving ? worklogSplit.destination.error : ""
    dialogWidth: Tokens.size.wideDialogWidth

    onAccepted: worklogSplit.split()
    onCancelled: worklogSplit.cancel()
    onOpened: timeField.forceActiveFocus()

    Connections {
        target: worklogSplit
        function onSplitCompleted() {
            root.close()
        }
    }

    RowLayout {
        Layout.fillWidth: true
        spacing: Tokens.spacing.small
        TaskDot {
            dotColor: theme.taskColor(catalog.colorNameOf(worklogSplit.sourceTaskId))
        }
        Txt {
            Layout.fillWidth: true
            text: worklogSplit.running ? qsTr("%1, %2 to now").arg((catalog.names[worklogSplit.sourceTaskId] ?? "")).arg(format.clockTime(worklogSplit.start)) : qsTr("%1, %2 to %3").arg((catalog.names[worklogSplit.sourceTaskId] ?? "")).arg(format.clockTime(worklogSplit.start)).arg(format.clockTime(worklogSplit.end))
            font.bold: true
        }
    }

    RowLayout {
        Layout.fillWidth: true
        spacing: Tokens.spacing.medium
        Txt {
            text: qsTr("Split at")
            level: 1
        }
        DraftField {
            visible: worklogSplit.needsDate
            text: worklogSplit.splitDate
            placeholderText: qsTr("YYYY-MM-DD")
            maximumLength: 10
            onTextEdited: worklogSplit.splitDate = text
            Accessible.name: qsTr("Split date")
        }
        DraftField {
            id: timeField
            text: worklogSplit.splitTime
            placeholderText: qsTr("HH:MM")
            maximumLength: 5
            onTextEdited: worklogSplit.splitTime = text
            Accessible.name: qsTr("Split time")
        }
    }

    ColumnLayout {
        Layout.fillWidth: true
        visible: worklogSplit.valid
        spacing: Tokens.spacing.small
        HalfRow {
            label: qsTr("Earlier")
            taskId: worklogSplit.earlierTaskId
            range: worklogSplit.earlierRange
            seconds: worklogSplit.earlierSeconds
        }
        HalfRow {
            label: qsTr("Later")
            taskId: worklogSplit.laterTaskId
            range: worklogSplit.laterRange
            seconds: worklogSplit.laterSeconds
        }
    }

    Txt {
        Layout.fillWidth: true
        visible: worklogSplit.validationMessage.length > 0
        text: worklogSplit.validationMessage
        level: 1
        wrapMode: Text.Wrap
        elide: Text.ElideNone
        Accessible.role: Accessible.StaticText
        Accessible.name: text
    }

    Txt {
        Layout.fillWidth: true
        visible: worklogSplit.running
        text: qsTr("This worklog is still running. The later half keeps running.")
        level: 1
        wrapMode: Text.Wrap
        elide: Text.ElideNone
    }

    RowLayout {
        Layout.fillWidth: true
        spacing: Tokens.spacing.medium
        CheckBox {
            text: qsTr("Move one half to…")
            checked: worklogSplit.moving
            font.family: theme.fontFamily
            font.pixelSize: Tokens.text.body
            Material.accent: theme.accent
            Material.foreground: theme.text
            onToggled: {
                worklogSplit.moving = checked
                if (checked)
                    picker.focusSearch()
            }
        }
        Item {
            Layout.fillWidth: true
        }
        RowLayout {
            visible: worklogSplit.moving
            spacing: Tokens.spacing.small
            HalfChoice {
                text: qsTr("Earlier")
                value: "earlier"
            }
            HalfChoice {
                text: qsTr("Later")
                value: "later"
            }
        }
    }

    DestinationPicker {
        id: picker
        Layout.fillWidth: true
        visible: worklogSplit.moving
        destination: worklogSplit.destination
        // Fewer rows than the move dialog, so the preview and the list fit together.
        visibleRows: 4
        onChosen: root.accept()
    }

    Txt {
        Layout.fillWidth: true
        text: qsTr("Times are in %1.").arg(worklogSplit.timeZone)
        level: 2
        font.pixelSize: Tokens.text.caption
    }
}
