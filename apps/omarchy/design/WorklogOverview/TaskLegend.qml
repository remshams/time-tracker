import QtQuick
import QtQuick.Layouts
import "../../src/Shared"
import "Fixture.js" as Fixture

// The day's time per task on one line, for a window too narrow for the right column. A task
// that doesn't fit whole is left out rather than cut.
Item {
    id: root

    property var day

    implicitHeight: row.implicitHeight

    Row {
        id: row
        spacing: Tokens.spacing.medium

        Repeater {
            model: Fixture.totalsByTask(root.day)
            RowLayout {
                required property var modelData
                spacing: Tokens.spacing.xSmall
                opacity: x + width <= root.width ? 1 : 0
                TaskDot {
                    dotColor: theme.taskColor(Fixture.tasks[parent.modelData.task].color)
                }
                Txt {
                    Layout.maximumWidth: OverviewTokens.size.legendNameWidth
                    text: Fixture.tasks[parent.modelData.task].name
                    font.pixelSize: Tokens.text.caption
                    level: 1
                }
                Txt {
                    text: format.hoursMinutes(parent.modelData.minutes * 60)
                    font.pixelSize: Tokens.text.caption
                }
            }
        }
    }
}
