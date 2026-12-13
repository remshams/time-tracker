import QtQuick
import QtQml.Models
import QtQuick.Controls
import QtQuick.Layouts
import "../../Shared"

// Worklogs grouped by day on a shared hour axis. Each bar sits where the work happened
// in the day; the running one ends in a blinking block, like a terminal cursor.
Item {
    id: root

    property bool focused: false
    property string selectedKey
    readonly property int labelWidth: Tokens.size.timelineLabelWidth
    readonly property int durationWidth: Tokens.size.timelineDurationWidth
    readonly property color taskColor: theme.taskColor(catalog.selectedTaskId, theme.dark)

    signal selected(string key)
    signal editTimesRequested(string id)
    signal moveRequested(string id)
    signal splitRequested(string id)
    signal deleteRequested(string id)
    signal menuClosed

    // The hour axis above the rows.
    Item {
        id: axis
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.leftMargin: Tokens.spacing.xxLarge + root.labelWidth
        anchors.rightMargin: Tokens.spacing.xLarge + root.durationWidth
        height: Tokens.size.axisHeight
        visible: history.count > 0

        readonly property int span: Math.max(1, history.axisEndHour - history.axisStartHour)
        // The smallest hour step whose labels, with a gap, fit between two neighbours.
        readonly property int labelStep: {
            const pitch = hourMetrics.width + Tokens.spacing.small
            for (const step of [1, 2, 3, 4, 6, 12]) {
                if (width * step / span >= pitch)
                    return step
            }
            return 12
        }

        TextMetrics {
            id: hourMetrics
            font.family: theme.fontFamily
            font.pixelSize: Tokens.text.caption
            text: "00"
        }

        Repeater {
            model: Math.max(0, history.axisEndHour - history.axisStartHour + 1)
            Txt {
                required property int index
                readonly property int hour: history.axisStartHour + index
                visible: hour % axis.labelStep === 0
                x: axis.width * index / axis.span - width / 2
                anchors.verticalCenter: parent.verticalCenter
                text: String(hour).padStart(2, "0")
                font.pixelSize: Tokens.text.caption
                level: 2
            }
        }
    }
    Rectangle {
        anchors.top: axis.bottom
        width: parent.width
        height: Tokens.border.hairline
        color: theme.line
        visible: axis.visible
    }

    ListView {
        id: days
        anchors.fill: parent
        anchors.topMargin: axis.visible ? axis.height + Tokens.border.hairline : 0
        clip: true
        // The store updates the rows in place, so a minute of running or a reload keeps
        // the other rows, their menus and the scroll position.
        model: history.timeline
        // Reading the keys too re-runs this after the rows change, which keeps the selected row in view.
        currentIndex: {
            history.timeline.entryKeys
            return history.timeline.indexOf(root.selectedKey)
        }
        highlightFollowsCurrentItem: false
        boundsBehavior: Flickable.StopAtBounds
        ScrollBar.vertical: ScrollBar {}
        topMargin: Tokens.spacing.medium
        bottomMargin: Tokens.spacing.large

        Accessible.role: Accessible.List
        Accessible.name: qsTr("Worklogs")

        onAtYEndChanged: if (atYEnd && history.hasMore && !history.loading) history.loadMore()
        onCurrentIndexChanged: if (currentIndex >= 0) positionViewAtIndex(currentIndex, ListView.Contain)

        delegate: DelegateChooser {
            role: "kind"

            // A day's header: its label and total. Days after the first keep a gap above them.
            DelegateChoice {
                roleValue: "day"
                delegate: Item {
                    id: dayHeader
                    required property int index
                    required property string label
                    required property var totalSeconds
                    required property string runningWorklogId
                    required property var runningSeconds
                    required property var runningOffset
                    width: ListView.view.width
                    height: Tokens.size.dayHeaderHeight + (index > 0 ? Tokens.spacing.small : 0)

                    RowLayout {
                        anchors.bottom: parent.bottom
                        width: parent.width
                        height: Tokens.size.dayHeaderHeight
                        Txt {
                            Layout.leftMargin: Tokens.spacing.xxLarge
                            Layout.fillWidth: true
                            text: dayHeader.label
                            font.bold: true
                            Accessible.role: Accessible.Heading
                            Accessible.name: text
                        }
                        Duration {
                            Layout.rightMargin: Tokens.spacing.xLarge
                            // The oldest day has no total while older worklogs are not loaded.
                            visible: dayHeader.totalSeconds !== undefined
                            seconds: {
                                // Only the day that holds the running worklog ticks, and only while it still runs.
                                if (dayHeader.runningWorklogId.length === 0 || dayHeader.runningWorklogId !== tracking.runningWorklogId)
                                    return dayHeader.totalSeconds
                                return dayHeader.totalSeconds - dayHeader.runningSeconds + Math.max(0, tracking.elapsedSeconds - dayHeader.runningOffset)
                            }
                            color: theme.textDim
                            pixelSize: Tokens.text.caption
                        }
                    }
                }
            }

            DelegateChoice {
                roleValue: "entry"
                delegate: WorklogEntryRow {
                    width: ListView.view.width
                    labelWidth: root.labelWidth
                    durationWidth: root.durationWidth
                    barColor: root.taskColor
                    selected: root.selectedKey === rowKey
                    focusedList: root.focused
                    onClicked: root.selected(rowKey)
                    onEditTimesRequested: root.editTimesRequested(worklogId)
                    onMoveRequested: root.moveRequested(worklogId)
                    onSplitRequested: root.splitRequested(worklogId)
                    onDeleteRequested: root.deleteRequested(worklogId)
                    onMenuClosed: root.menuClosed()
                }
            }
        }

        footer: Item {
            width: days.width
            height: history.hasMore || history.loading ? Tokens.size.footerHeight : 0
            Txt {
                anchors.centerIn: parent
                visible: history.hasMore || history.loading
                text: history.loading ? qsTr("Loading worklogs") : qsTr("Load older worklogs")
                level: 1
                MouseArea {
                    anchors.fill: parent
                    cursorShape: Qt.PointingHandCursor
                    onClicked: history.loadMore()
                }
            }
        }
    }

    Txt {
        anchors.left: parent.left
        anchors.top: parent.top
        anchors.margins: Tokens.spacing.xxLarge
        visible: history.loaded && history.count === 0 && history.error.length === 0
        text: catalog.selectedArchived ? qsTr("No worklogs.") : qsTr("No worklogs yet. Space starts tracking this task.")
        Accessible.role: Accessible.StaticText
        Accessible.name: text
        level: 1
    }
    Txt {
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: parent.top
        anchors.margins: Tokens.spacing.xxLarge
        visible: history.error.length > 0
        text: history.error
        Accessible.role: Accessible.StaticText
        Accessible.name: text
        color: theme.danger
        wrapMode: Text.Wrap
    }
}
