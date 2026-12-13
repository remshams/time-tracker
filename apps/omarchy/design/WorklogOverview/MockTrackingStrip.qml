import QtQuick
import QtQuick.Layouts
import "../../src/Shared"
import "Fixture.js" as Fixture

// src/App/TrackingStrip.qml with fixture values. The "Today" column moved to the sidebar's
// day overview row, and the window-wide share bar under the strip moved there too.
Rectangle {
    id: root

    readonly property color taskColor: theme.taskColor(Fixture.tasks.t1.color)

    implicitHeight: Tokens.size.stripHeight
    color: theme.panel

    Rectangle {
        width: Tokens.border.stripe
        height: parent.height
        color: root.taskColor
    }

    RowLayout {
        anchors.fill: parent
        anchors.leftMargin: Tokens.spacing.xLarge
        anchors.rightMargin: Tokens.spacing.xLarge
        spacing: Tokens.spacing.medium

        Txt {
            Layout.preferredWidth: Tokens.size.glyphSlot
            horizontalAlignment: Text.AlignHCenter
            text: "▶"
            font.pixelSize: Tokens.text.glyph
            color: root.taskColor
        }
        ColumnLayout {
            Layout.fillWidth: true
            spacing: Tokens.spacing.xxSmall
            Txt {
                Layout.fillWidth: true
                text: Fixture.tasks.t1.name
                font.pixelSize: Tokens.text.title
                font.bold: true
            }
            Txt {
                Layout.fillWidth: true
                font.pixelSize: Tokens.text.caption
                level: 1
                text: qsTr("Running since 15:30. Press s to stop it.")
            }
        }
        Duration {
            seconds: (Fixture.now - Fixture.at(15, 30)) * 60
            pixelSize: Tokens.text.display
            bold: true
        }
    }
}
