import QtQuick
import "../../src/Shared"

// A dashed outline for untracked time. Drawn with Canvas so it renders without a GPU too.
Canvas {
    id: root

    property color strokeColor: theme.line

    onWidthChanged: requestPaint()
    onHeightChanged: requestPaint()
    onPaint: {
        const context = getContext("2d")
        context.reset()
        context.fillStyle = theme.background
        context.fillRect(0, 0, width, height)
        context.strokeStyle = root.strokeColor
        context.lineWidth = Tokens.border.hairline
        context.setLineDash([OverviewTokens.size.dash, OverviewTokens.size.dash])
        context.strokeRect(0.5, 0.5, width - 1, height - 1)
    }
}
