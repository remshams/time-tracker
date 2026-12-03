import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import "../../Shared"

// Today's notes in the main area: every task with time today, its rounded time and its note.
// Tab edits the next task, ctrl+enter saves, esc discards the draft or, without one, goes back
// to the tasks. ctrl+shift+c copies the day for a spreadsheet.
FocusScope {
    id: root

    signal closeRequested

    // Reads the notes and takes the keyboard. An open draft gets its editor back.
    function open() {
        dailyNotes.reload()
        root.forceActiveFocus()
        Qt.callLater(root.focusDraft)
    }
    function focusDraft() {
        for (let index = 0; index < rows.count; ++index) {
            const item = rows.itemAt(index)
            if (item && item.editing)
                item.focusEditor()
        }
    }
    function ensureVisible(item) {
        const top = item.mapToItem(column, 0, 0).y
        if (top < flick.contentY)
            flick.contentY = top
        else if (top + item.height > flick.contentY + flick.height)
            flick.contentY = Math.min(top, column.height - flick.height)
    }

    Keys.onPressed: event => {
        const control = event.modifiers & Qt.ControlModifier
        const shift = event.modifiers & Qt.ShiftModifier
        if (control && shift && event.key === Qt.Key_C) {
            dailyNotes.copyDay()
        } else if (event.key === Qt.Key_Tab) {
            dailyNotes.advance(1)
        } else if (event.key === Qt.Key_Backtab) {
            dailyNotes.advance(-1)
        } else if (event.key === Qt.Key_Escape) {
            if (dailyNotes.editingTaskId.length > 0)
                dailyNotes.discard()
            else
                root.closeRequested()
        } else {
            return
        }
        event.accepted = true
    }

    // A closed editor gives the keyboard back to the page, so its keys keep working.
    Connections {
        target: dailyNotes
        function onDraftChanged() {
            if (root.visible && dailyNotes.editingTaskId.length === 0 && !root.activeFocus)
                root.forceActiveFocus()
        }
    }

    ColumnLayout {
        anchors.fill: parent
        spacing: 0

        RowLayout {
            Layout.fillWidth: true
            Layout.leftMargin: Tokens.spacing.xxLarge
            Layout.rightMargin: Tokens.spacing.xLarge
            Layout.topMargin: Tokens.spacing.xLarge
            spacing: Tokens.spacing.large

            ColumnLayout {
                Layout.fillWidth: true
                spacing: Tokens.spacing.small
                Txt {
                    Layout.fillWidth: true
                    text: qsTr("Today's notes")
                    font.pixelSize: Tokens.text.heading
                    font.bold: true
                    Accessible.role: Accessible.Heading
                    Accessible.name: text
                }
                Txt {
                    Layout.fillWidth: true
                    text: dailyNotes.subtitle
                    level: 1
                    Accessible.role: Accessible.StaticText
                    Accessible.name: text
                }
            }

            // The primary action, filled with the accent like a dialog's primary button.
            Rectangle {
                id: copyDay
                visible: dailyNotes.totalCount > 0
                Layout.alignment: Qt.AlignTop
                implicitWidth: copyLabel.implicitWidth + 2 * Tokens.spacing.large
                implicitHeight: copyLabel.implicitHeight + 2 * Tokens.spacing.medium
                color: copyMouse.containsMouse ? Qt.alpha(theme.accent, Tokens.emphasis.accentHover) : theme.accent
                radius: theme.radius

                Accessible.role: Accessible.Button
                Accessible.name: qsTr("Copy day")
                Accessible.onPressAction: dailyNotes.copyDay()

                Txt {
                    id: copyLabel
                    anchors.centerIn: parent
                    // The Nerd Font copy icon.
                    text: "  " + qsTr("Copy day")
                    font.bold: true
                    color: theme.background
                }
                MouseArea {
                    id: copyMouse
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: dailyNotes.copyDay()
                }
            }
        }

        Txt {
            visible: dailyNotes.loadError.length > 0
            Layout.fillWidth: true
            Layout.leftMargin: Tokens.spacing.xxLarge
            Layout.rightMargin: Tokens.spacing.xLarge
            Layout.topMargin: Tokens.spacing.small
            text: qsTr("Notes could not be read: %1").arg(dailyNotes.loadError)
            color: theme.danger
            wrapMode: Text.Wrap
            elide: Text.ElideNone
            Accessible.role: Accessible.AlertMessage
            Accessible.name: text
        }

        Rectangle {
            Layout.fillWidth: true
            Layout.topMargin: Tokens.spacing.large
            Layout.preferredHeight: Tokens.border.hairline
            color: theme.line
        }

        Flickable {
            id: flick
            visible: dailyNotes.totalCount > 0
            Layout.fillWidth: true
            Layout.fillHeight: true
            contentHeight: column.height
            clip: true
            boundsBehavior: Flickable.StopAtBounds
            ScrollBar.vertical: ScrollBar {}

            Accessible.role: Accessible.List
            Accessible.name: qsTr("Today's tasks")

            Column {
                id: column
                width: flick.width

                Repeater {
                    id: rows
                    model: dailyNotes.rowIds
                    delegate: NoteRow {
                        id: noteRow
                        width: column.width
                        onEditRequested: taskId => dailyNotes.moveTo(taskId)
                        onDiscarded: root.forceActiveFocus()
                        onCopyDayRequested: dailyNotes.copyDay()
                        onEditorShown: root.ensureVisible(noteRow)
                    }
                }
            }
        }

        Item {
            visible: dailyNotes.totalCount === 0
            Layout.fillWidth: true
            Layout.fillHeight: true

            ColumnLayout {
                anchors.centerIn: parent
                anchors.verticalCenterOffset: -Tokens.spacing.xxLarge
                width: Math.min(implicitWidth, parent.width - 2 * Tokens.spacing.xLarge)
                spacing: Tokens.spacing.medium

                Txt {
                    Layout.alignment: Qt.AlignHCenter
                    // The Nerd Font file icon.
                    text: ""
                    font.pixelSize: Tokens.text.display
                    level: 2
                }
                Txt {
                    Layout.alignment: Qt.AlignHCenter
                    text: qsTr("No notes to write yet")
                    font.pixelSize: Tokens.text.title
                    font.bold: true
                }
                Txt {
                    Layout.fillWidth: true
                    horizontalAlignment: Text.AlignHCenter
                    text: qsTr("Each task you track today gets a line here for what you worked on.")
                    wrapMode: Text.Wrap
                    elide: Text.ElideNone
                    level: 1
                    Accessible.role: Accessible.StaticText
                    Accessible.name: text
                }
            }
        }
    }
}
