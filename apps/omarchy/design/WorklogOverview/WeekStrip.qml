import QtQuick
import QtQuick.Layouts
import "../../src/Shared"
import "Fixture.js" as Fixture

// The last seven days, oldest first: weekday, date, total and a thin bar split by task. The
// bars share one scale, the longest day of the week.
RowLayout {
    id: root

    property int selectedIndex: Fixture.todayIndex
    property bool compact: false
    readonly property int longest: Math.max(...Fixture.days.map(day => Fixture.dayMinutes(day)))

    spacing: Tokens.spacing.xSmall

    Repeater {
        model: Fixture.days
        delegate: Item {
            id: cell
            required property var modelData
            required property int index
            readonly property bool selected: index === root.selectedIndex
            readonly property bool today: modelData.today === true
            readonly property int total: Fixture.dayMinutes(modelData)

            Layout.fillWidth: true
            Layout.preferredWidth: 1
            Layout.minimumWidth: 0
            Layout.preferredHeight: root.compact ? OverviewTokens.size.compactWeekCellHeight : OverviewTokens.size.weekCellHeight

            Rectangle {
                anchors.fill: parent
                radius: Math.min(Tokens.radius.small, theme.radius)
                color: cell.selected ? theme.selection : "transparent"
            }
            Rectangle {
                visible: cell.selected
                anchors.bottom: parent.bottom
                width: parent.width
                height: Tokens.border.focus
                color: theme.accent
            }

            ColumnLayout {
                anchors.fill: parent
                anchors.leftMargin: Tokens.spacing.small
                anchors.rightMargin: Tokens.spacing.small
                anchors.topMargin: Tokens.spacing.small
                anchors.bottomMargin: Tokens.spacing.small + Tokens.border.focus
                spacing: Tokens.spacing.xSmall

                RowLayout {
                    Layout.fillWidth: true
                    spacing: Tokens.spacing.xSmall
                    Txt {
                        Layout.fillWidth: true
                        text: (root.compact ? cell.modelData.short.slice(0, 2) : cell.modelData.short) + " " + cell.modelData.date
                        font.pixelSize: Tokens.text.caption
                        font.bold: cell.selected
                        color: cell.today ? theme.accent : cell.selected ? theme.text : theme.textDim
                    }
                    Txt {
                        visible: !root.compact
                        text: cell.total > 0 ? format.hoursMinutes(cell.total * 60) : "–"
                        level: cell.total > 0 ? 0 : 2
                        font.bold: cell.selected
                    }
                }

                Item {
                    id: bar
                    Layout.fillWidth: true
                    Layout.preferredHeight: Tokens.size.shareBarHeight
                    Rectangle {
                        anchors.fill: parent
                        color: theme.line
                        opacity: Tokens.emphasis.track
                    }
                    Row {
                        height: parent.height
                        Repeater {
                            model: Fixture.totalsByTask(cell.modelData)
                            Rectangle {
                                required property var modelData
                                height: parent.height
                                width: bar.width * modelData.minutes / root.longest
                                color: theme.taskColor(Fixture.tasks[modelData.task].color)
                            }
                        }
                    }
                }
            }
        }
    }
}
