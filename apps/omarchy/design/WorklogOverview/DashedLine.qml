import QtQuick
import "../../src/Shared"

// A dashed horizontal rule, the edge of a folded stretch.
Canvas {
    id: root

    property color strokeColor: theme.textFaint

    height: Tokens.border.hairline
    onWidthChanged: requestPaint()
    onPaint: {
        const context = getContext("2d")
        context.reset()
        context.fillStyle = root.strokeColor
        const dash = OverviewTokens.size.dash
        for (let x = 0; x < width; x += 2 * dash)
            context.fillRect(x, 0, dash, height)
    }
}
