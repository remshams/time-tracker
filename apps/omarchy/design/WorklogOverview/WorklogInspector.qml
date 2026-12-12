import QtQuick
import QtQuick.Layouts
import "../../src/Shared"
import "Fixture.js" as Fixture

// The right column with a worklog selected: its task, length and times, and the actions
// that open the existing dialogs.
Item {
    id: root

    property var entry
    readonly property var task: Fixture.tasks[entry.task]
    readonly property int minutes: Fixture.endOf(entry) - entry.start

    ColumnLayout {
        anchors.fill: parent
        anchors.margins: Tokens.spacing.large
        spacing: Tokens.spacing.medium

        RowLayout {
            Layout.fillWidth: true
            Txt {
                Layout.fillWidth: true
                text: qsTr("Worklog")
                font.bold: true
            }
            KeyHint {
                keys: "esc"
                action: qsTr("close")
                clickable: true
            }
        }

        RowLayout {
            Layout.fillWidth: true
            Layout.topMargin: Tokens.spacing.xSmall
            spacing: Tokens.spacing.small
            TaskDot {
                dotColor: theme.taskColor(root.task.color)
            }
            Txt {
                Layout.fillWidth: true
                text: root.task.name
            }
        }

        ColumnLayout {
            Layout.fillWidth: true
            spacing: Tokens.spacing.xSmall
            Duration {
                seconds: root.minutes * 60
                pixelSize: Tokens.text.heading
                bold: true
            }
            Txt {
                text: Fixture.clock(root.entry.start) + " – " + (root.entry.end === null ? qsTr("now") : Fixture.clock(root.entry.end))
                font.pixelSize: Tokens.text.title
                level: 1
            }
        }

        Rectangle {
            Layout.fillWidth: true
            Layout.topMargin: Tokens.spacing.small
            Layout.preferredHeight: Tokens.border.hairline
            color: theme.line
        }

        Repeater {
            model: [{
                    "key": "t",
                    "label": qsTr("Edit times…")
                }, {
                    "key": "x",
                    "label": qsTr("Split…")
                }, {
                    "key": "m",
                    "label": qsTr("Move to task…")
                }, {
                    "key": "d",
                    "label": qsTr("Delete…"),
                    "danger": true
                }]
            RowLayout {
                required property var modelData
                Layout.fillWidth: true
                Layout.preferredHeight: Tokens.size.listRowHeight
                spacing: 0
                Txt {
                    Layout.preferredWidth: OverviewTokens.size.actionKeyWidth
                    text: parent.modelData.key
                    font.bold: true
                    color: theme.accent
                }
                Txt {
                    Layout.fillWidth: true
                    text: parent.modelData.label
                    color: parent.modelData.danger ? theme.danger : theme.text
                }
            }
        }

        Item {
            Layout.fillHeight: true
        }

        Txt {
            Layout.fillWidth: true
            text: qsTr("j k step through the worklogs.")
            wrapMode: Text.Wrap
            font.pixelSize: Tokens.text.caption
            level: 2
        }
    }
}
