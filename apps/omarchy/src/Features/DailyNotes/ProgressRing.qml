import QtQuick
import "../../Shared"

// How many of today's tasks have a note: a ring that fills clockwise. The missing-note color
// while notes are missing, the complete color once every task has one.
Canvas {
    id: root

    property int done: 0
    property int total: 1
    readonly property bool complete: done >= total
    readonly property color trackColor: theme.line
    readonly property color arcColor: complete ? theme.noteComplete : theme.noteMissing

    implicitWidth: Tokens.notes.ring
    implicitHeight: Tokens.notes.ring

    onDoneChanged: requestPaint()
    onTotalChanged: requestPaint()
    onTrackColorChanged: requestPaint()
    onArcColorChanged: requestPaint()

    onPaint: {
        const context = getContext("2d")
        context.reset()
        const stroke = Tokens.notes.ringStroke
        const radius = (Math.min(width, height) - stroke) / 2
        context.lineWidth = stroke
        context.strokeStyle = trackColor
        context.beginPath()
        context.arc(width / 2, height / 2, radius, 0, 2 * Math.PI)
        context.stroke()
        const share = Math.min(1, done / Math.max(1, total))
        if (share <= 0)
            return
        context.strokeStyle = arcColor
        context.beginPath()
        context.arc(width / 2, height / 2, radius, -Math.PI / 2, -Math.PI / 2 + 2 * Math.PI * share)
        context.stroke()
    }
}
