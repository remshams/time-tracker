import QtQuick
import QtQuick.Layouts
import "../../Shared"

// One task on Today's notes: its dot, name and rounded time today, and its note. The note is
// plain text until the row is edited; then the editor takes its place.
Item {
    id: row

    required property string modelData
    readonly property string taskId: modelData
    readonly property var task: {
        dailyNotes.revision // Re-reads the row on every change of the store's rows.
        return dailyNotes.row(taskId)
    }
    readonly property bool editing: dailyNotes.editingTaskId === taskId
    readonly property color taskColor: theme.taskColor(task.colorName ?? "")
    readonly property string note: task.note ?? ""

    signal editRequested(string taskId)
    signal discarded
    signal copyDayRequested
    // The editor appeared; the page scrolls it into view.
    signal editorShown

    function focusEditor() {
        if (editorLoader.item)
            editorLoader.item.focusEditor()
    }

    implicitHeight: content.implicitHeight + 2 * Tokens.spacing.large + Tokens.border.hairline

    Accessible.role: Accessible.ListItem
    Accessible.name: {
        let text = qsTr("%1, %2").arg(task.name ?? "").arg(task.duration ?? "")
        if (task.running)
            text += ", " + qsTr("running")
        if (task.archived)
            text += ", " + qsTr("archived")
        return text + ", " + (note.length > 0 ? note : qsTr("no note"))
    }

    RowLayout {
        id: content
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: parent.top
        anchors.leftMargin: Tokens.spacing.xxLarge
        anchors.rightMargin: Tokens.spacing.xLarge
        anchors.topMargin: Tokens.spacing.large
        spacing: Tokens.spacing.xLarge

        GridLayout {
            Layout.preferredWidth: Tokens.notes.taskColumnWidth
            Layout.maximumWidth: Tokens.notes.taskColumnWidth
            Layout.alignment: Qt.AlignTop
            columns: 2
            columnSpacing: Tokens.spacing.medium
            rowSpacing: Tokens.spacing.xSmall

            Item {
                Layout.preferredWidth: Tokens.size.runningDot
                Layout.preferredHeight: Tokens.size.runningDot
                TaskDot {
                    anchors.centerIn: parent
                    dotColor: row.taskColor
                    size: row.task.running ? Tokens.size.runningDot : Tokens.size.dot
                }
            }
            Txt {
                Layout.fillWidth: true
                text: row.task.name ?? ""
                font.bold: true
                level: row.task.archived ? 1 : 0
            }
            Item {
                Layout.preferredWidth: Tokens.size.runningDot
            }
            RowLayout {
                spacing: Tokens.spacing.small
                Txt {
                    text: row.task.duration ?? ""
                }
                Txt {
                    visible: row.task.running === true
                    text: qsTr("running")
                    font.pixelSize: Tokens.text.caption
                    color: row.taskColor
                }
                Rectangle {
                    visible: row.task.archived === true
                    implicitWidth: archivedLabel.implicitWidth + 2 * Tokens.spacing.xSmall
                    implicitHeight: archivedLabel.implicitHeight + Tokens.spacing.xxSmall
                    color: "transparent"
                    border.color: theme.line
                    border.width: Tokens.border.hairline
                    radius: Math.min(Tokens.radius.small, theme.radius)
                    Txt {
                        id: archivedLabel
                        anchors.centerIn: parent
                        text: qsTr("Archived")
                        font.pixelSize: Tokens.text.caption
                        level: 1
                    }
                }
            }
        }

        Item {
            Layout.fillWidth: true
            Layout.alignment: Qt.AlignTop
            implicitHeight: row.editing ? editorLoader.implicitHeight : noteView.implicitHeight

            ColumnLayout {
                id: noteView
                visible: !row.editing
                width: parent.width
                spacing: 0

                Txt {
                    visible: row.note.length > 0
                    Layout.fillWidth: true
                    text: row.note
                    wrapMode: Text.Wrap
                    elide: Text.ElideNone
                }
                RowLayout {
                    visible: row.note.length === 0
                    Layout.fillWidth: true
                    spacing: Tokens.spacing.small
                    Rectangle {
                        implicitWidth: Tokens.notes.missingDot
                        implicitHeight: Tokens.notes.missingDot
                        radius: width / 2
                        color: theme.noteMissing
                    }
                    Txt {
                        Layout.fillWidth: true
                        text: qsTr("What did you work on?")
                        level: 2
                    }
                }
            }
            MouseArea {
                anchors.fill: noteView
                enabled: !row.editing
                cursorShape: Qt.IBeamCursor
                onClicked: row.editRequested(row.taskId)
            }

            Loader {
                id: editorLoader
                width: parent.width
                active: row.editing
                sourceComponent: NoteEditor {
                    width: editorLoader.width
                    taskName: row.task.name ?? ""
                    onSaveRequested: dailyNotes.save()
                    onSaveAndCopyRequested: dailyNotes.saveAndCopy()
                    onDiscardRequested: {
                        dailyNotes.discard()
                        row.discarded()
                    }
                    onAdvanceRequested: step => dailyNotes.advance(step)
                    onCopyDayRequested: row.copyDayRequested()
                }
                onLoaded: {
                    item.focusEditor()
                    row.editorShown()
                }
            }
        }
    }

    Rectangle {
        anchors.bottom: parent.bottom
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.leftMargin: Tokens.spacing.xxLarge
        anchors.rightMargin: Tokens.spacing.xLarge
        height: Tokens.border.hairline
        color: theme.line
    }
}
