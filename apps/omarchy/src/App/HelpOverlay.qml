import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import "../Shared"

// Every shortcut, opened with ?.
Popup {
    id: root

    readonly property var groups: [{
            "title": qsTr("Tasks"),
            "keys": [["j  k  ↓  ↑", qsTr("Select the next or previous task")], ["Tab", qsTr("Switch between Active and Archived")], ["/", qsTr("Filter tasks")], ["n", qsTr("New task")], ["e", qsTr("Rename the selected task")], ["a", qsTr("Archive or unarchive the selected task")], ["A", qsTr("Archive inactive tasks")]]
        }, {
            "title": qsTr("Tracking"),
            "keys": [["space", qsTr("Start the selected task, or stop it while it runs")], ["s", qsTr("Stop tracking")]]
        }, {
            "title": qsTr("Worklogs"),
            "keys": [["l  →", qsTr("Move to the worklogs")], ["h  ←", qsTr("Back to the tasks")], ["j  k", qsTr("Select the next or previous worklog")], ["t", qsTr("Edit the worklog's times")], ["m", qsTr("Move the worklog to another task")], ["x", qsTr("Split the worklog")], ["d", qsTr("Delete the worklog")]]
        }, {
            "title": qsTr("App"),
            "keys": [["r", qsTr("Reload")], [",", qsTr("Settings")], ["?", qsTr("Show or hide this list")], ["q", qsTr("Quit. Tracking keeps running.")]]
        }]

    parent: Overlay.overlay
    anchors.centerIn: parent
    // In a small window the list keeps a margin, falls back to one column and scrolls.
    width: Math.min(implicitWidth, parent.width - 2 * Tokens.spacing.large)
    height: Math.min(implicitHeight, parent.height - 2 * Tokens.spacing.large)
    modal: true
    focus: true
    padding: Tokens.spacing.xLarge
    closePolicy: Popup.CloseOnEscape | Popup.CloseOnPressOutside

    Overlay.modal: Rectangle {
        color: Qt.alpha(theme.background, Tokens.emphasis.scrim)
    }
    background: Rectangle {
        color: theme.background
        border.color: theme.accent
        border.width: Tokens.border.focus
        radius: theme.radius
    }

    contentItem: ColumnLayout {
        spacing: Tokens.spacing.large
        focus: true
        Keys.onPressed: event => {
            if (event.text === "?") {
                root.close()
                event.accepted = true
                return
            }
            // The list scrolls with the keys that move a selection elsewhere.
            const step = event.key === Qt.Key_J || event.key === Qt.Key_Down ? 1 : event.key === Qt.Key_K || event.key === Qt.Key_Up ? -1 : 0
            if (step !== 0) {
                scroller.contentY = Math.max(0, Math.min(scroller.contentHeight - scroller.height, scroller.contentY + step * Tokens.size.listRowHeight))
                event.accepted = true
            }
        }
        Txt {
            text: qsTr("Keys")
            font.pixelSize: Tokens.text.title
            font.bold: true
            Accessible.role: Accessible.Heading
            Accessible.name: text
        }
        Flickable {
            id: scroller
            Layout.fillWidth: true
            Layout.fillHeight: true
            implicitWidth: grid.implicitWidth
            implicitHeight: grid.implicitHeight
            contentWidth: width
            contentHeight: grid.implicitHeight
            clip: true
            boundsBehavior: Flickable.StopAtBounds
            ScrollBar.vertical: ScrollBar {}

            GridLayout {
                id: grid
                readonly property real widestGroup: {
                    let widest = 0
                    for (let index = 0; index < groups.count; ++index) {
                        const group = groups.itemAt(index)
                        if (group)
                            widest = Math.max(widest, group.implicitWidth)
                    }
                    return widest
                }
                width: scroller.width
                // Two columns only where both fit next to each other.
                columns: 2 * widestGroup + columnSpacing + 2 * root.padding <= root.parent.width - 2 * Tokens.spacing.large ? 2 : 1
                columnSpacing: Tokens.spacing.xxLarge
                rowSpacing: Tokens.spacing.large
                Repeater {
                    id: groups
                    model: root.groups
                    ColumnLayout {
                        required property var modelData
                        Layout.alignment: Qt.AlignTop
                        spacing: Tokens.spacing.small
                        Txt {
                            text: parent.modelData.title
                            font.bold: true
                            level: 1
                        }
                        Repeater {
                            model: parent.modelData.keys
                            RowLayout {
                                required property var modelData
                                spacing: Tokens.spacing.medium
                                Txt {
                                    Layout.preferredWidth: Tokens.size.keyColumnWidth
                                    text: parent.modelData[0]
                                    color: theme.accent
                                    font.bold: true
                                }
                                Txt {
                                    text: parent.modelData[1]
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}
