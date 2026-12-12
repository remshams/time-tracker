import QtQuick
import QtQuick.Layouts
import "../../src/Shared"
import "Fixture.js" as Fixture

// The tt-desktop window with the day overview selected in the sidebar. Static fixture data;
// the runner sets `scenario` and grabs the window.
Rectangle {
    id: root

    // "today", "thursday", "selected" or "small".
    property string scenario: "today"
    readonly property int dayIndex: scenario === "thursday" ? 5 : Fixture.todayIndex
    readonly property string selectedId: scenario === "selected" ? "w5" : ""

    color: theme.background

    ColumnLayout {
        anchors.fill: parent
        spacing: 0

        MockTrackingStrip {
            Layout.fillWidth: true
        }
        Rectangle {
            Layout.fillWidth: true
            Layout.preferredHeight: Tokens.border.hairline
            color: theme.line
        }

        RowLayout {
            Layout.fillWidth: true
            Layout.fillHeight: true
            spacing: 0

            MockSidebar {
                Layout.preferredWidth: Math.max(Tokens.size.sidebarMinimumWidth, Math.min(Tokens.size.sidebarMaximumWidth, root.width * 0.3))
                Layout.fillHeight: true
            }
            Rectangle {
                Layout.preferredWidth: Tokens.border.hairline
                Layout.fillHeight: true
                color: theme.line
            }
            DayOverview {
                Layout.fillWidth: true
                Layout.fillHeight: true
                dayIndex: root.dayIndex
                selectedId: root.selectedId
            }
        }

        MockStatusLine {
            Layout.fillWidth: true
            worklogSelected: root.selectedId.length > 0
        }
    }
}
