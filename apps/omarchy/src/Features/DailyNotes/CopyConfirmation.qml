import QtQuick
import QtQuick.Layouts
import "../../Shared"

// The store's short message after a copy, flat like a Hyprland window with a green border.
// A hint, such as why `w` did nothing, gets a plain border and no check.
Rectangle {
    id: root

    visible: dailyNotes.message.length > 0
    implicitWidth: row.implicitWidth + 2 * Tokens.spacing.large
    implicitHeight: row.implicitHeight + 2 * Tokens.spacing.medium
    color: theme.panel
    border.color: dailyNotes.messageIsHint ? theme.line : theme.noteComplete
    border.width: Tokens.border.focus
    radius: theme.radius

    Accessible.role: Accessible.StaticText
    Accessible.name: dailyNotes.message

    MouseArea {
        anchors.fill: parent
        onClicked: dailyNotes.clearMessage()
    }

    RowLayout {
        id: row
        anchors.centerIn: parent
        width: Math.min(implicitWidth, root.width - 2 * Tokens.spacing.large)
        spacing: Tokens.spacing.small
        Txt {
            visible: !dailyNotes.messageIsHint
            text: "✓"
            font.bold: true
            color: theme.noteComplete
        }
        Txt {
            Layout.fillWidth: true
            text: dailyNotes.message
        }
    }
}
