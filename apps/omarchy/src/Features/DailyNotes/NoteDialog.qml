import QtQuick
import QtQuick.Layouts
import "../../Shared"

// Writes the selected task's note from the sidebar (w). Shows how the row copies; ctrl+enter
// saves and ctrl+d saves and copies the row.
TrackerDialog {
    id: root

    readonly property var task: {
        dailyNotes.revision
        return dailyNotes.row(dailyNotes.editingTaskId)
    }

    // Waits for the save of another task's draft that edit() started.
    property bool waitingForSave: false

    // Opens the dialog for a task with time today, or shows why not. When another task's draft
    // has to be saved first, the dialog opens once that save ends: on this task, or on the other
    // one with its error. A draft over the limit doesn't start a save, so the dialog opens on it
    // at once.
    function openFor(taskId) {
        root.waitingForSave = false
        if (!dailyNotes.edit(taskId))
            dailyNotes.hintWhyNoEdit()
        else if (dailyNotes.saving)
            root.waitingForSave = true
        else
            root.open()
    }

    title: root.task.name ?? ""
    titleDotColor: theme.taskColor(root.task.colorName ?? "")
    titleDetail: root.task.duration ? qsTr("today %1").arg(root.task.duration) : ""
    hintKeys: "ctrl+d"
    hintAction: qsTr("save and copy row")
    dialogWidth: Tokens.size.wideDialogWidth
    primaryText: qsTr("Save")
    primaryEnabled: dailyNotes.canSave
    busy: dailyNotes.saving

    onOpened: editor.focusEditor()
    onAccepted: dailyNotes.save()
    // Closing without saving drops the draft.
    onCancelled: dailyNotes.discard()

    Connections {
        target: dailyNotes
        function onSaved() {
            root.close()
        }
        function onSaveFinished() {
            if (!root.waitingForSave)
                return
            root.waitingForSave = false
            // Without a draft the data source changed or the task lost its time; the dialog
            // stays closed.
            if (dailyNotes.editingTaskId.length > 0)
                root.open()
        }
    }

    NoteEditor {
        id: editor
        Layout.fillWidth: true
        taskName: root.task.name ?? ""
        // Tab reaches Reload and the dialog's buttons.
        advancesRows: false
        onSaveRequested: root.accept()
        onSaveAndCopyRequested: dailyNotes.saveAndCopy()
        // A running save keeps the dialog open, so a failure has somewhere to show.
        onDiscardRequested: if (!dailyNotes.saving) root.close()
        onCopyDayRequested: dailyNotes.copyDay()
    }
    Txt {
        Layout.fillWidth: true
        text: {
            // Re-runs on every change of the draft or the rows.
            dailyNotes.revision
            dailyNotes.draft
            return qsTr("Copies as: %1").arg(dailyNotes.draftPreview())
        }
        // The note shows its characters as typed, markup included.
        textFormat: Text.PlainText
        // A multi-line note would stretch the dialog, so the preview stops after a few lines.
        wrapMode: Text.Wrap
        maximumLineCount: Tokens.notes.copyPreviewLines
        font.pixelSize: Tokens.text.caption
        color: theme.accent
        Accessible.role: Accessible.StaticText
        Accessible.name: text
    }
}
