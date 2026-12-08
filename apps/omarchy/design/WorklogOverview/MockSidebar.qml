import QtQuick
import QtQuick.Layouts
import "../../src/Shared"
import "Fixture.js" as Fixture

// src/App/TaskSidebar.qml with the day overview row on top. The row is a destination like a
// task: selecting it (o) shows the overview in the detail pane, and no task is selected then.
Rectangle {
    id: root

    color: theme.panel

    ColumnLayout {
        anchors.fill: parent
        spacing: 0

        DestinationRow {
            Layout.fillWidth: true
            Layout.topMargin: Tokens.spacing.small
            selected: true
        }
        Rectangle {
            Layout.fillWidth: true
            Layout.topMargin: Tokens.spacing.small
            Layout.preferredHeight: Tokens.border.hairline
            color: theme.line
        }

        RowLayout {
            Layout.fillWidth: true
            Layout.leftMargin: Tokens.spacing.large
            Layout.rightMargin: Tokens.spacing.medium
            Layout.topMargin: Tokens.spacing.medium
            Layout.bottomMargin: Tokens.spacing.small
            spacing: Tokens.spacing.large

            Repeater {
                model: [qsTr("Active"), qsTr("Archived")]
                delegate: Column {
                    required property string modelData
                    required property int index
                    spacing: Tokens.spacing.xSmall
                    Txt {
                        text: parent.modelData
                        font.bold: parent.index === 0
                        level: parent.index === 0 ? 0 : 1
                    }
                    Rectangle {
                        width: parent.width
                        height: Tokens.border.focus
                        color: parent.index === 0 ? theme.accent : "transparent"
                    }
                }
            }
            Item {
                Layout.fillWidth: true
            }
            Txt {
                text: "+"
                font.pixelSize: Tokens.text.glyph
                level: 1
            }
        }

        ListView {
            Layout.fillWidth: true
            Layout.fillHeight: true
            Layout.topMargin: Tokens.spacing.xSmall
            clip: true
            interactive: false
            model: Fixture.taskOrder
            delegate: MockTaskRow {
                required property string modelData
                width: ListView.view.width
                taskId: modelData
            }
        }

        Rectangle {
            Layout.fillWidth: true
            Layout.preferredHeight: Tokens.border.hairline
            color: theme.line
        }
        Txt {
            Layout.fillWidth: true
            Layout.margins: Tokens.spacing.medium
            Layout.leftMargin: Tokens.spacing.large
            text: qsTr("Archive inactive tasks")
            font.pixelSize: Tokens.text.caption
            level: 1
        }
    }
}
