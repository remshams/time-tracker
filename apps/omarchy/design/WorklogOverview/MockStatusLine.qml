import QtQuick
import QtQuick.Layouts
import "../../src/Shared"

// src/App/StatusLine.qml with the overview's keys: [ and ] step through days, l moves into
// the timeline, and the worklog keys work on the selected block.
Rectangle {
    id: root

    property bool worklogSelected: false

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
        clip: true

        KeyHint {
            keys: "s"
            action: qsTr("stop")
        }
        KeyHint {
            visible: !root.worklogSelected
            keys: "[ ]"
            action: qsTr("day")
        }
        KeyHint {
            visible: !root.worklogSelected
            keys: "l"
            action: qsTr("worklogs")
        }
        KeyHint {
            visible: root.worklogSelected
            keys: "t"
            action: qsTr("edit times")
        }
        KeyHint {
            visible: root.worklogSelected
            keys: "x"
            action: qsTr("split")
        }
        KeyHint {
            visible: root.worklogSelected
            keys: "m"
            action: qsTr("move")
        }
        KeyHint {
            visible: root.worklogSelected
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
            font.pixelSize: Tokens.text.caption
            level: 2
            text: qsTr("Local database")
        }
    }
}
