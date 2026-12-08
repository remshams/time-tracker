import QtQuick
import QtQuick.Layouts
import "../../src/Shared"
import "Fixture.js" as Fixture

// One worklog on the day timeline: a tint of the task color with the color down the left
// edge, like the tracking strip. The running worklog is hatched. A selected block gets the
// accent border of a focused window and its keys along the bottom edge.
Item {
    id: root

    property var entry
    property string previousShort
    property bool selected: false
    readonly property var task: Fixture.tasks[entry.task]
    readonly property color taskColor: theme.taskColor(task.color)
    readonly property bool twoLines: height >= OverviewTokens.size.twoLineBlockHeight
    readonly property string range: Fixture.moment(entry.start, previousShort) + " – " + (entry.running ? qsTr("now") : Fixture.clock(entry.end))
    // The part inside this day, so the blocks add up to the day's total.
    readonly property int minutes: Fixture.minutesInDay(entry)
    readonly property int textLeft: Tokens.border.stripe + Tokens.spacing.small

    Rectangle {
        anchors.fill: parent
        radius: Math.min(Tokens.radius.small, theme.radius)
        // Opaque, so the hour lines behind the block don't show through.
        color: Qt.tint(theme.background, Qt.alpha(root.taskColor, theme.dark ? OverviewTokens.emphasis.blockTintDark : OverviewTokens.emphasis.blockTint))
    }

    // Diagonal stripes over the running worklog, which has no end yet.
    Canvas {
        visible: root.entry.running
        anchors.fill: parent
        onWidthChanged: requestPaint()
        onHeightChanged: requestPaint()
        onPaint: {
            const context = getContext("2d")
            context.reset()
            context.strokeStyle = Qt.alpha(root.taskColor, OverviewTokens.emphasis.hatch)
            context.lineWidth = Tokens.border.hairline
            const pitch = OverviewTokens.size.hatchPitch
            context.beginPath()
            for (let x = -height; x < width; x += pitch) {
                context.moveTo(x, height)
                context.lineTo(x + height, 0)
            }
            context.stroke()
        }
    }

    Rectangle {
        width: Tokens.border.stripe
        height: parent.height
        color: root.taskColor
    }

    // Name and times on two lines in a tall block.
    ColumnLayout {
        visible: root.twoLines
        anchors.left: parent.left
        anchors.right: duration.left
        anchors.top: parent.top
        anchors.leftMargin: root.textLeft
        anchors.rightMargin: Tokens.spacing.small
        anchors.topMargin: Tokens.spacing.xSmall + Tokens.border.focus
        spacing: Tokens.spacing.xxSmall
        Txt {
            Layout.fillWidth: true
            text: root.task.name
            font.bold: root.entry.running || root.selected
        }
        Txt {
            Layout.fillWidth: true
            text: root.range
            font.pixelSize: Tokens.text.caption
            color: root.entry.running ? root.taskColor : theme.textDim
            font.bold: root.entry.running
        }
    }

    // Name and times on one line in a short block.
    RowLayout {
        visible: !root.twoLines
        anchors.left: parent.left
        anchors.right: duration.left
        anchors.leftMargin: root.textLeft
        anchors.rightMargin: Tokens.spacing.small
        anchors.verticalCenter: parent.verticalCenter
        spacing: Tokens.spacing.medium
        Txt {
            Layout.fillWidth: true
            Layout.maximumWidth: implicitWidth
            text: root.task.name
            font.bold: root.selected
        }
        // The times stay whole; the name gives way.
        Txt {
            text: root.range
            font.pixelSize: Tokens.text.caption
            level: 1
        }
        Item {
            Layout.fillWidth: true
        }
    }

    Txt {
        id: duration
        anchors.right: parent.right
        anchors.rightMargin: Tokens.spacing.small
        anchors.top: root.twoLines ? parent.top : undefined
        anchors.topMargin: Tokens.spacing.xSmall + Tokens.border.focus
        anchors.verticalCenter: root.twoLines ? undefined : parent.verticalCenter
        text: format.hoursMinutes(root.minutes * 60)
        color: root.entry.running ? root.taskColor : theme.text
        font.bold: root.entry.running
    }

    Rectangle {
        visible: root.selected
        anchors.fill: parent
        radius: Math.min(Tokens.radius.small, theme.radius)
        color: "transparent"
        border.color: theme.accent
        border.width: Tokens.border.focus
    }

    // The selected worklog's keys, the same ones its context menu and the status line show.
    Rectangle {
        visible: root.selected
        anchors.right: parent.right
        anchors.bottom: parent.bottom
        anchors.margins: Tokens.spacing.xSmall + Tokens.border.focus
        width: keys.implicitWidth + 2 * Tokens.spacing.small
        height: keys.implicitHeight + 2 * Tokens.spacing.xSmall
        radius: Math.min(Tokens.radius.small, theme.radius)
        color: theme.background
        border.color: theme.line
        border.width: Tokens.border.hairline

        Row {
            id: keys
            anchors.centerIn: parent
            spacing: Tokens.spacing.medium
            KeyHint {
                keys: "t"
                action: qsTr("times")
                clickable: true
            }
            KeyHint {
                keys: "x"
                action: qsTr("split")
                clickable: true
            }
            KeyHint {
                keys: "m"
                action: qsTr("move")
                clickable: true
            }
            KeyHint {
                keys: "d"
                action: qsTr("delete")
                clickable: true
            }
        }
    }
}
