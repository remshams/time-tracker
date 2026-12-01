import QtQuick
import QtQuick.Controls
import QtQuick.Controls.Material
import QtQuick.Layouts

// One date or time input of a dialog. Return reaches the dialog, which runs its primary action.
TextField {
    Layout.fillWidth: true
    // A stretch weight, not a size: the fields of a row share the width equally.
    Layout.preferredWidth: 1
    font.family: theme.fontFamily
    font.pixelSize: Tokens.text.body
    selectByMouse: true
    inputMethodHints: Qt.ImhPreferNumbers
    Material.accent: theme.accent
    Material.foreground: theme.text
    Material.containerStyle: Material.Outlined
    // Tab lands on a selected field, so typing replaces the old value.
    onActiveFocusChanged: if (activeFocus && focusReason !== Qt.MouseFocusReason) selectAll()
}
