import QtQuick
import QtQuick.Layouts
import "../../src/Shared"
import "Fixture.js" as Fixture

// The detail pane while the overview is selected: the day's title, the last seven days, the
// day on a vertical timeline and, beside it, the totals or the selected worklog.
Rectangle {
    id: root

    property int dayIndex: Fixture.todayIndex
    property string selectedId
    readonly property var day: Fixture.days[dayIndex]
    readonly property bool isToday: dayIndex === Fixture.todayIndex
    readonly property bool compact: width < OverviewTokens.size.compactDetailWidth
    readonly property int sideMargin: compact ? Tokens.spacing.large : Tokens.spacing.xxLarge

    color: theme.background

    ColumnLayout {
        anchors.fill: parent
        spacing: 0

        // Title, date and the day keys, laid out like TaskDetail's header.
        RowLayout {
            Layout.fillWidth: true
            Layout.leftMargin: root.sideMargin
            Layout.rightMargin: root.sideMargin
            Layout.topMargin: root.compact ? Tokens.spacing.medium : Tokens.spacing.xLarge
            Layout.bottomMargin: root.compact ? Tokens.spacing.small : Tokens.spacing.large
            spacing: Tokens.spacing.large

            ColumnLayout {
                Layout.fillWidth: true
                spacing: Tokens.spacing.xSmall
                Txt {
                    Layout.fillWidth: true
                    text: root.isToday ? qsTr("Today") : root.dayIndex === Fixture.todayIndex - 1 ? qsTr("Yesterday") : root.day.weekday
                    font.pixelSize: root.compact ? Tokens.text.title : Tokens.text.heading
                    font.bold: true
                }
                Txt {
                    Layout.fillWidth: true
                    text: qsTr("%1, %2 November 2026").arg(root.day.weekday).arg(root.day.date)
                    font.pixelSize: root.compact ? Tokens.text.caption : Tokens.text.body
                    level: 1
                }
            }
            KeyHint {
                Layout.alignment: Qt.AlignTop
                keys: "["
                action: qsTr("previous")
                clickable: true
            }
            KeyHint {
                Layout.alignment: Qt.AlignTop
                keys: "]"
                action: qsTr("next")
                clickable: true
                active: !root.isToday
            }
            KeyHint {
                Layout.alignment: Qt.AlignTop
                visible: !root.compact
                keys: "."
                action: qsTr("today")
                clickable: true
                active: !root.isToday
            }
        }

        WeekStrip {
            Layout.fillWidth: true
            Layout.minimumWidth: 0
            Layout.leftMargin: root.sideMargin
            Layout.rightMargin: root.sideMargin
            selectedIndex: root.dayIndex
            compact: root.compact
        }

        // In a narrow window the right column gives way to one line of totals.
        TaskLegend {
            Layout.fillWidth: true
            Layout.minimumWidth: 0
            Layout.leftMargin: root.sideMargin
            Layout.rightMargin: root.sideMargin
            Layout.topMargin: Tokens.spacing.small
            visible: root.compact
            day: root.day
        }

        Rectangle {
            Layout.fillWidth: true
            Layout.topMargin: root.compact ? Tokens.spacing.small : Tokens.spacing.large
            Layout.preferredHeight: Tokens.border.hairline
            color: theme.line
        }

        RowLayout {
            Layout.fillWidth: true
            Layout.fillHeight: true
            spacing: 0

            DayTimeline {
                Layout.fillWidth: true
                Layout.fillHeight: true
                day: root.day
                previousShort: Fixture.days[Math.max(0, root.dayIndex - 1)].short
                isToday: root.isToday
                selectedId: root.selectedId
                rightMargin: root.compact ? Tokens.spacing.large : Tokens.spacing.xLarge
            }
            Rectangle {
                visible: !root.compact
                Layout.preferredWidth: Tokens.border.hairline
                Layout.fillHeight: true
                color: theme.line
            }
            Loader {
                visible: !root.compact
                active: !root.compact
                Layout.preferredWidth: OverviewTokens.size.summaryWidth
                Layout.fillHeight: true
                sourceComponent: root.selectedId.length > 0 ? inspector : summary
            }
        }
    }

    Component {
        id: summary
        DaySummary {
            day: root.day
            dayIndex: root.dayIndex
        }
    }
    Component {
        id: inspector
        WorklogInspector {
            entry: root.day.entries.find(entry => entry.id === root.selectedId)
        }
    }
}
