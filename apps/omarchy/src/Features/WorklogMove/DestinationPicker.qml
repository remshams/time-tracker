import QtQuick
import QtQuick.Controls
import QtQuick.Controls.Material
import QtQuick.Layouts
import "../../Shared"

// The destination search of a dialog: a field and the matching tasks below it. The field
// keeps the keyboard, so typing narrows the list and Up and Down choose; Return reaches
// the dialog.
ColumnLayout {
    id: root

    // The WorklogDestinationSearch that holds the query, the candidates and the chosen task.
    required property var destination
    property int visibleRows: 6

    // A task was double-clicked.
    signal chosen

    function focusSearch() {
        search.forceActiveFocus()
    }

    spacing: Tokens.spacing.medium

    TextField {
        id: search
        Layout.fillWidth: true
        text: root.destination.query
        placeholderText: qsTr("Search tasks")
        font.family: theme.fontFamily
        font.pixelSize: Tokens.text.body
        selectByMouse: true
        Material.accent: theme.accent
        Material.foreground: theme.text
        Material.containerStyle: Material.Outlined
        // The field has the keyboard, so Up and Down choose the destination from here.
        Keys.onUpPressed: root.destination.moveSelection(-1)
        Keys.onDownPressed: root.destination.moveSelection(1)
        onTextEdited: root.destination.query = text
        Accessible.name: qsTr("Search tasks")
    }

    Rectangle {
        Layout.fillWidth: true
        Layout.preferredHeight: root.visibleRows * Tokens.size.listRowHeight
        color: theme.panel
        border.color: theme.line
        radius: theme.radius

        ListView {
            id: candidateList
            anchors.fill: parent
            anchors.margins: Tokens.border.hairline
            clip: true
            model: root.destination.candidates
            currentIndex: root.destination.currentIndex
            highlightFollowsCurrentItem: false
            boundsBehavior: Flickable.StopAtBounds
            // The older results stay up while a new search runs, dimmed so they read as pending.
            opacity: root.destination.fresh ? 1 : Tokens.emphasis.staleResults
            ScrollBar.vertical: ScrollBar {}

            Accessible.role: Accessible.List
            Accessible.name: qsTr("Destination tasks")

            onCurrentIndexChanged: positionViewAtIndex(currentIndex, ListView.Contain)

            delegate: Rectangle {
                id: row
                required property string taskId
                required property string name
                required property int index
                readonly property bool selected: index === root.destination.currentIndex

                width: ListView.view.width
                height: Tokens.size.listRowHeight
                color: selected ? theme.selection : "transparent"

                Accessible.role: Accessible.ListItem
                Accessible.name: name
                Accessible.selected: selected

                RowLayout {
                    anchors.fill: parent
                    anchors.leftMargin: Tokens.spacing.medium
                    anchors.rightMargin: Tokens.spacing.medium
                    spacing: Tokens.spacing.small
                    TaskDot {
                        dotColor: theme.taskColor(catalog.colorNameOf(row.taskId))
                    }
                    Txt {
                        Layout.fillWidth: true
                        text: row.name
                    }
                }
                MouseArea {
                    anchors.fill: parent
                    onClicked: root.destination.select(row.index)
                    onDoubleClicked: {
                        root.destination.select(row.index)
                        root.chosen()
                    }
                }
            }
        }

        Txt {
            anchors.centerIn: parent
            visible: candidateList.count === 0
            text: root.destination.searching ? qsTr("Searching tasks") : qsTr("No matching tasks")
            level: 1
        }
    }
}
