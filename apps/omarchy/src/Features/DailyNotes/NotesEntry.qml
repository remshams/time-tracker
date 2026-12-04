import QtQuick
import QtQuick.Layouts
import "../../Shared"

// The Notes line at the top of the sidebar: how many of today's tasks have a note. Opens
// Today's notes.
Item {
    id: root

    property bool selected: false
    // The sidebar has the keyboard; a selection without it shows dimmed, like a task row.
    property bool focusedList: true
    readonly property bool counted: dailyNotes.known && dailyNotes.totalCount > 0

    signal activated

    implicitHeight: Tokens.notes.entryHeight

    Accessible.role: Accessible.Button
    Accessible.name: counted ? qsTr("Notes, %1 of %2 written").arg(dailyNotes.doneCount).arg(dailyNotes.totalCount) : qsTr("Notes")
    Accessible.selected: selected
    Accessible.onPressAction: root.activated()

    Rectangle {
        anchors.fill: parent
        anchors.leftMargin: Tokens.spacing.small
        anchors.rightMargin: Tokens.spacing.small
        radius: Math.min(Tokens.radius.small, theme.radius)
        color: root.selected ? theme.selection : mouse.containsMouse ? Qt.alpha(theme.selection, Tokens.emphasis.hover) : "transparent"
        opacity: root.selected && !root.focusedList ? Tokens.emphasis.unfocusedSelection : 1
    }
    Rectangle {
        visible: root.selected
        x: Tokens.spacing.small
        width: Tokens.border.focus
        height: parent.height
        color: theme.accent
    }

    MouseArea {
        id: mouse
        anchors.fill: parent
        hoverEnabled: true
        cursorShape: Qt.PointingHandCursor
        onClicked: root.activated()
    }

    RowLayout {
        anchors.fill: parent
        anchors.leftMargin: Tokens.spacing.large
        anchors.rightMargin: Tokens.spacing.large
        spacing: Tokens.spacing.medium

        Txt {
            Layout.preferredWidth: Tokens.size.runningDot
            horizontalAlignment: Text.AlignHCenter
            // The Nerd Font file icon, which Omarchy's system font carries.
            text: ""
            color: root.selected ? theme.accent : theme.textDim
        }
        Txt {
            Layout.fillWidth: true
            text: qsTr("Notes")
            font.bold: root.selected
        }
        ProgressRing {
            visible: root.counted
            done: dailyNotes.doneCount
            total: dailyNotes.totalCount
        }
        Txt {
            visible: root.counted
            text: dailyNotes.doneCount + "/" + dailyNotes.totalCount
            font.pixelSize: Tokens.text.caption
            level: 1
        }
    }
}
