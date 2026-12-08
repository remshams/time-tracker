import QtQuick
import QtQuick.Controls
import QtQuick.Controls.Material
import QtQuick.Layouts

// The frame every dialog uses: a title, the feature's content, an error line and the
// actions. It looks like a focused Hyprland window: flat, with the accent as border.
// Return runs the primary action, Escape cancels.
Popup {
    id: root

    property string title
    property string primaryText: qsTr("Save")
    property bool primaryEnabled: true
    property bool destructive: false
    property bool busy: false
    property string error
    property int dialogWidth: Tokens.size.dialogWidth
    default property alias content: body.data

    signal accepted
    signal cancelled

    function accept() {
        if (root.primaryEnabled && !root.busy) {
            root.accepted()
        }
    }

    parent: Overlay.overlay
    anchors.centerIn: parent
    // A layout ignores an implicit width set on it, so the frame fixes the width itself. In a
    // small window the dialog keeps a margin, and its content scrolls between title and actions.
    width: Math.min(root.dialogWidth, parent.width - 2 * Tokens.spacing.large)
    height: Math.min(implicitHeight, parent.height - 2 * Tokens.spacing.large)
    modal: true
    focus: true
    padding: 0
    // A running write keeps the dialog open, so its answer always has somewhere to show.
    closePolicy: root.busy ? Popup.NoAutoClose : Popup.CloseOnEscape
    onClosed: root.cancelled()

    Material.roundedScale: theme.radius
    Overlay.modal: Rectangle {
        color: Qt.alpha(theme.background, Tokens.emphasis.scrim)
    }

    background: Rectangle {
        color: theme.background
        border.color: root.destructive ? theme.danger : theme.accent
        border.width: Tokens.border.focus
        radius: theme.radius
    }

    contentItem: ColumnLayout {
        // Without a text field in the dialog, this keeps the keyboard on the Return and Escape handling.
        focus: true
        spacing: 0

        Keys.onReturnPressed: root.accept()
        Keys.onEnterPressed: root.accept()

        Txt {
            Layout.fillWidth: true
            Layout.margins: Tokens.spacing.xLarge
            Layout.bottomMargin: Tokens.spacing.medium
            text: root.title
            font.pixelSize: Tokens.text.title
            font.bold: true
            Accessible.role: Accessible.Heading
            Accessible.name: root.title
        }

        Flickable {
            id: scroller
            Layout.fillWidth: true
            Layout.fillHeight: true
            Layout.preferredHeight: body.implicitHeight
            contentWidth: width
            contentHeight: body.implicitHeight
            clip: true
            boundsBehavior: Flickable.StopAtBounds
            ScrollBar.vertical: ScrollBar {}

            // Scrolls the field that takes the keyboard into view.
            function reveal(item) {
                for (let parent = item; parent; parent = parent.parent) {
                    if (parent === body) {
                        const top = item.mapToItem(body, 0, 0).y
                        if (top < contentY)
                            contentY = top
                        else if (top + item.height > contentY + height)
                            contentY = Math.min(contentHeight - height, top + item.height - height)
                        return
                    }
                }
            }

            ColumnLayout {
                id: body
                x: Tokens.spacing.xLarge
                width: scroller.width - 2 * Tokens.spacing.xLarge
                spacing: Tokens.spacing.medium
            }
        }
        Connections {
            target: root.opened ? scroller.Window.window : null
            function onActiveFocusItemChanged() {
                if (scroller.Window.activeFocusItem)
                    scroller.reveal(scroller.Window.activeFocusItem)
            }
        }

        Txt {
            Layout.fillWidth: true
            Layout.leftMargin: Tokens.spacing.xLarge
            Layout.rightMargin: Tokens.spacing.xLarge
            Layout.topMargin: Tokens.spacing.medium
            visible: root.error.length > 0
            text: root.error
            color: theme.danger
            wrapMode: Text.Wrap
            elide: Text.ElideNone
            Accessible.role: Accessible.AlertMessage
            Accessible.name: root.error
        }

        RowLayout {
            Layout.fillWidth: true
            Layout.margins: Tokens.spacing.xLarge
            Layout.topMargin: Tokens.spacing.large
            spacing: Tokens.spacing.small

            BusyIndicator {
                Layout.preferredWidth: Tokens.size.glyphSlot
                Layout.preferredHeight: Tokens.size.glyphSlot
                running: root.busy
                visible: root.busy
                Material.accent: theme.accent
            }
            Item {
                Layout.fillWidth: true
            }
            Button {
                text: qsTr("Cancel")
                flat: true
                enabled: !root.busy
                font.family: theme.fontFamily
                Material.foreground: theme.textDim
                onClicked: root.close()
            }
            Button {
                text: root.primaryText
                enabled: root.primaryEnabled && !root.busy
                font.family: theme.fontFamily
                highlighted: true
                Material.accent: root.destructive ? theme.danger : theme.accent
                Material.foreground: theme.background
                onClicked: root.accept()
            }
        }
    }
}
