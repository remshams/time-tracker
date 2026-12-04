import QtQuick
import QtQuick.Layouts
import "../Shared"

// The bottom line: the keys for the focused pane and where the data comes from.
Rectangle {
    id: root

    property bool historyFocused: false
    property bool notesOpen: false
    readonly property bool notesListed: notesOpen && dailyNotes.totalCount > 0

    implicitHeight: Tokens.size.statusLineHeight
    color: theme.panel

    Rectangle {
        width: parent.width
        height: Tokens.border.hairline
        color: theme.line
    }

    RowLayout {
        anchors.fill: parent
        anchors.leftMargin: Tokens.spacing.large
        anchors.rightMargin: Tokens.spacing.large
        spacing: Tokens.spacing.large

        KeyHint {
            visible: !root.notesOpen
            keys: "space"
            action: tracking.running && tracking.runningTaskId === catalog.selectedTaskId ? qsTr("stop") : qsTr("start")
            active: tracking.available
        }
        KeyHint {
            visible: !root.notesOpen && !root.historyFocused
            keys: "n"
            action: qsTr("new")
        }
        KeyHint {
            visible: !root.notesOpen && !root.historyFocused
            keys: "e"
            action: qsTr("rename")
        }
        KeyHint {
            visible: !root.notesOpen && !root.historyFocused
            keys: "/"
            action: qsTr("filter")
        }
        KeyHint {
            visible: !root.notesOpen && !root.historyFocused
            keys: "N"
            action: qsTr("notes")
        }
        KeyHint {
            visible: root.notesListed
            keys: "tab"
            action: qsTr("next task")
        }
        KeyHint {
            visible: root.notesListed
            keys: "ctrl+enter"
            action: qsTr("save")
        }
        KeyHint {
            visible: root.notesListed && dailyNotes.editingTaskId.length > 0
            keys: "esc"
            action: qsTr("discard")
        }
        KeyHint {
            visible: root.notesListed
            keys: "ctrl+shift+c"
            action: qsTr("copy day")
        }
        KeyHint {
            visible: root.notesOpen && dailyNotes.editingTaskId.length === 0
            keys: "esc"
            action: qsTr("back to tasks")
        }
        KeyHint {
            visible: !root.notesOpen && root.historyFocused
            keys: "t"
            action: qsTr("edit times")
        }
        KeyHint {
            visible: !root.notesOpen && root.historyFocused
            keys: "m"
            action: qsTr("move")
        }
        KeyHint {
            visible: !root.notesOpen && root.historyFocused
            keys: "x"
            action: qsTr("split")
        }
        KeyHint {
            visible: !root.notesOpen && root.historyFocused
            keys: "d"
            action: qsTr("delete")
        }
        KeyHint {
            keys: "?"
            action: qsTr("all keys")
        }
        Item {
            Layout.fillWidth: true
        }
        Txt {
            // A long failure reason elides instead of pushing the key hints away.
            Layout.maximumWidth: root.width * 0.5
            font.pixelSize: Tokens.text.caption
            color: connection.status === "unavailable" ? theme.danger : theme.textFaint
            text: {
                const source = connection.remote ? connection.serverUrl : qsTr("Local database")
                // The reason tells the user what to fix, for example a wrong port or a stopped server.
                if (connection.status === "unavailable")
                    return connection.statusMessage.length > 0 ? qsTr("%1 unavailable: %2").arg(source).arg(connection.statusMessage) : qsTr("%1 unavailable").arg(source)
                if (connection.status === "connecting")
                    return qsTr("Connecting to %1").arg(source)
                return source
            }
            Accessible.role: Accessible.StaticText
            Accessible.name: text
        }
    }
}
