import QtQuick
import QtQuick.Controls
import QtQuick.Controls.Material
import QtQuick.Layouts
import "../../Shared"

// The editor of the store's draft, with the length counter, the conflict message, a failed
// read after a conflict and the save error under it, with Reload after an unconfirmed save. The page and the note dialog both use it and decide what the keys do.
ColumnLayout {
    id: root

    property string taskName
    // Tab and shift+tab move to the next or previous row. Off, they move the focus as usual.
    property bool advancesRows: true
    property int editorHeight: dailyNotes.counterVisible ? Tokens.notes.tallEditorHeight : Tokens.notes.editorHeight

    signal saveRequested
    signal saveAndCopyRequested
    signal discardRequested
    signal advanceRequested(int step)
    signal copyDayRequested

    // Moves the keyboard to the next or previous control that can take it. The chain also holds
    // the hidden Reload buttons, so those are skipped.
    function moveFocus(forward) {
        let next = area.nextItemInFocusChain(forward)
        while (next && next !== area && !(next.visible && next.enabled))
            next = next.nextItemInFocusChain(forward)
        if (next)
            next.forceActiveFocus(forward ? Qt.TabFocusReason : Qt.BacktabFocusReason)
    }

    function focusEditor() {
        area.forceActiveFocus()
        area.cursorPosition = area.length
    }

    spacing: Tokens.spacing.small

    Rectangle {
        Layout.fillWidth: true
        Layout.preferredHeight: root.editorHeight
        color: theme.background
        border.color: area.activeFocus && !dailyNotes.conflict ? theme.accent : theme.line
        border.width: area.activeFocus && !dailyNotes.conflict ? Tokens.border.focus : Tokens.border.hairline
        radius: theme.radius

        ScrollView {
            anchors.fill: parent
            anchors.margins: Tokens.border.focus
            clip: true

            TextArea {
                id: area
                text: dailyNotes.draft
                placeholderText: qsTr("What did you work on?")
                placeholderTextColor: theme.textFaint
                wrapMode: TextEdit.Wrap
                font.family: theme.fontFamily
                font.pixelSize: Tokens.text.body
                color: theme.text
                selectByMouse: true
                readOnly: dailyNotes.saving
                leftPadding: Tokens.spacing.medium
                rightPadding: Tokens.spacing.medium
                topPadding: Tokens.spacing.medium
                bottomPadding: Tokens.spacing.medium
                background: null
                Material.accent: theme.accent
                Accessible.name: qsTr("Note for %1").arg(root.taskName)

                onTextChanged: dailyNotes.draft = text

                Keys.onPressed: event => {
                    const control = event.modifiers & Qt.ControlModifier
                    const shift = event.modifiers & Qt.ShiftModifier
                    if (control && (event.key === Qt.Key_Return || event.key === Qt.Key_Enter)) {
                        root.saveRequested()
                    } else if (control && shift && event.key === Qt.Key_C) {
                        root.copyDayRequested()
                    } else if (control && !shift && event.key === Qt.Key_D) {
                        root.saveAndCopyRequested()
                    } else if (event.key === Qt.Key_Escape) {
                        root.discardRequested()
                    } else if (event.key === Qt.Key_Tab || event.key === Qt.Key_Backtab) {
                        const forward = event.key === Qt.Key_Tab
                        if (root.advancesRows)
                            root.advanceRequested(forward ? 1 : -1)
                        else
                            root.moveFocus(forward)
                    } else {
                        return
                    }
                    event.accepted = true
                }
            }
        }
    }

    Txt {
        visible: dailyNotes.counterVisible
        Layout.fillWidth: true
        horizontalAlignment: Text.AlignRight
        text: dailyNotes.counterText
        font.pixelSize: Tokens.text.caption
        color: dailyNotes.canSave || dailyNotes.saving ? theme.warning : theme.danger
        Accessible.role: Accessible.StaticText
        Accessible.name: text
    }

    Rectangle {
        visible: dailyNotes.conflict
        Layout.fillWidth: true
        implicitHeight: conflictRow.implicitHeight + 2 * Tokens.spacing.medium
        color: Qt.alpha(theme.danger, Tokens.emphasis.noteTint)
        border.color: theme.danger
        border.width: Tokens.border.hairline
        radius: theme.radius

        RowLayout {
            id: conflictRow
            anchors.fill: parent
            anchors.leftMargin: Tokens.spacing.medium
            anchors.rightMargin: Tokens.spacing.small
            spacing: Tokens.spacing.small

            Txt {
                // The Nerd Font warning sign.
                text: ""
                color: theme.danger
            }
            Txt {
                Layout.fillWidth: true
                text: qsTr("This note changed in another window or on another computer. Your text wasn't saved.")
                font.pixelSize: Tokens.text.caption
                wrapMode: Text.Wrap
                elide: Text.ElideNone
                Accessible.role: Accessible.AlertMessage
                Accessible.name: text
            }
            Button {
                text: qsTr("Reload")
                flat: true
                font.family: theme.fontFamily
                Material.foreground: theme.text
                onClicked: {
                    dailyNotes.reloadAfterConflict()
                    root.focusEditor()
                }
            }
        }
    }

    // The page shows a failed read in its header; the note dialog has only this line.
    Txt {
        visible: (dailyNotes.conflict || dailyNotes.uncertain) && dailyNotes.loadError.length > 0
        Layout.fillWidth: true
        text: qsTr("Notes could not be read: %1").arg(dailyNotes.loadError)
        color: theme.danger
        wrapMode: Text.Wrap
        elide: Text.ElideNone
        Accessible.role: Accessible.AlertMessage
        Accessible.name: text
    }

    RowLayout {
        visible: dailyNotes.saveError.length > 0
        Layout.fillWidth: true
        spacing: Tokens.spacing.small

        Txt {
            Layout.fillWidth: true
            text: dailyNotes.saveError
            color: theme.danger
            wrapMode: Text.Wrap
            elide: Text.ElideNone
            Accessible.role: Accessible.AlertMessage
            Accessible.name: text
        }
        // An unconfirmed save may have stored the note; Reload reads it and keeps the draft.
        Button {
            visible: dailyNotes.uncertain
            text: qsTr("Reload")
            flat: true
            font.family: theme.fontFamily
            Material.foreground: theme.text
            onClicked: {
                dailyNotes.reloadAfterConflict()
                root.focusEditor()
            }
        }
    }
}
