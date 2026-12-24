import QtQuick
import QtQuick.Layouts
import "../Shared"

// The bottom line: the keys for the focused pane and where the data comes from.
Rectangle {
    id: root

    property bool historyFocused: false
    // The selected worklog, empty when the worklog pane has no rows.
    property string selectedWorklogId
    readonly property bool taskSelected: catalog.selectedTaskId.length > 0
    readonly property bool worklogSelected: selectedWorklogId.length > 0
    readonly property bool worklogRunning: tracking.running && tracking.runningWorklogId === selectedWorklogId

    implicitHeight: Tokens.size.statusLineHeight
    color: theme.panel

    Rectangle {
        width: parent.width
        height: Tokens.border.hairline
        color: theme.line
    }

    RowLayout {
        id: row
        anchors.fill: parent
        anchors.leftMargin: Tokens.spacing.large
        anchors.rightMargin: Tokens.spacing.large
        spacing: Tokens.spacing.large

        Item {
            // Gives way in a narrow window, so that the data source and a failure stay readable. The ? key lists all keys.
            Layout.fillWidth: true
            Layout.fillHeight: true
            clip: true

            RowLayout {
                id: hints
                anchors.left: parent.left
                anchors.top: parent.top
                anchors.bottom: parent.bottom
                spacing: Tokens.spacing.large

                KeyHint {
                    // Space does nothing without a task or on an archived one.
                    visible: root.taskSelected && !catalog.selectedArchived
                    keys: "space"
                    action: tracking.running && tracking.runningTaskId === catalog.selectedTaskId ? qsTr("stop") : qsTr("start")
                    active: tracking.available
                }
                KeyHint {
                    visible: !root.historyFocused
                    keys: "n"
                    action: qsTr("new")
                }
                KeyHint {
                    visible: !root.historyFocused && root.taskSelected
                    keys: "e"
                    action: qsTr("rename")
                }
                KeyHint {
                    visible: !root.historyFocused && root.taskSelected
                    keys: "a"
                    action: catalog.selectedArchived ? qsTr("unarchive") : qsTr("archive")
                }
                KeyHint {
                    visible: !root.historyFocused
                    keys: "/"
                    action: qsTr("filter")
                }
                KeyHint {
                    visible: root.historyFocused && root.worklogSelected
                    keys: "t"
                    action: qsTr("edit times")
                }
                KeyHint {
                    visible: root.historyFocused && root.worklogSelected
                    keys: "m"
                    action: qsTr("move")
                }
                KeyHint {
                    visible: root.historyFocused && root.worklogSelected
                    keys: "x"
                    action: qsTr("split")
                }
                KeyHint {
                    visible: root.historyFocused && root.worklogSelected
                    keys: "d"
                    action: qsTr("delete")
                    // A running worklog can't be deleted.
                    active: !root.worklogRunning
                }
                KeyHint {
                    keys: "?"
                    action: qsTr("all keys")
                }
            }
        }
        Txt {
            // A long failure reason takes the space beside the key hints. In a narrow window it cuts some hints
            // to get half of the line, and elides instead of pushing all of them away.
            Layout.maximumWidth: Math.max(root.width * 0.5, row.width - hints.implicitWidth - row.spacing)
            font.pixelSize: Tokens.text.caption
            color: connection.status === "unavailable" ? theme.danger : theme.textFaint
            text: {
                const source = connection.remote ? connection.serverUrl : qsTr("Local database")
                // The reason tells the user what to fix, for example a wrong port or a stopped server.
                // It comes first, so a narrow window cuts the server's address instead.
                if (connection.status === "unavailable")
                    return connection.statusMessage.length > 0 ? qsTr("%1 (%2 unavailable)").arg(connection.statusMessage).arg(source) : qsTr("%1 unavailable").arg(source)
                if (connection.status === "connecting")
                    return qsTr("Connecting to %1").arg(source)
                return source
            }
            Accessible.role: Accessible.StaticText
            Accessible.name: text
        }
    }
}
