#include <QCoreApplication>
#include <QDebug>
#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QJsonArray>
#include <QPointer>
#include <QRegularExpression>
#include <algorithm>
#include <QQmlComponent>
#include <QQmlContext>
#include <QQmlEngine>
#include <QQuickItem>
#include <QQuickWindow>
#include <QSignalSpy>
#include <QTemporaryDir>
#include <QTest>

#include "Features/Tracking/TrackingStore.h"
#include "Shared/Format.h"
#include "Shared/TaskColor.h"
#include "Shared/Theme.h"
#include "TestRegistry.h"
#include "ViewSupport.h"
#include "WorklogFixture.h"

using namespace TestSupport;

namespace {

// The delegate item whose `rowKey` is `key`, searched through the visual tree.
QQuickItem *rowItem(QQuickItem *item, const QString &key) {
    return ViewSupport::findItem(item, [&key](const QQuickItem *candidate) {
        return candidate->property("rowKey").toString() == key && candidate->property("startLabel").isValid();
    });
}

QObject *menuOf(QQuickItem *row) {
    const QList<QObject *> children = row->findChildren<QObject *>();
    for (QObject *child : children) {
        if (child->inherits("QQuickMenu")) {
            return child;
        }
    }
    return nullptr;
}

// A history page with `worklogs` and no older page.
BridgeReply page(const QJsonArray &worklogs) {
    return BridgeReply::success(
        QJsonObject{{QStringLiteral("worklogs"), worklogs}, {QStringLiteral("nextCursor"), QJsonValue::Null}});
}

// The real WorklogTimeline.qml with the real stores in a shown window.
struct TimelineView {
    WorklogFixture &f;
    TrackingStore tracking{&f.gateway, &f.clock};
    Format format;
    QTemporaryDir state;
    Theme theme{state.path(), 4};
    QQmlEngine engine;
    std::unique_ptr<QObject> created;
    QQuickWindow window;
    QQuickItem *timeline = nullptr;

    explicit TimelineView(WorklogFixture &fixture, int width = 800) : f(fixture) {
        engine.rootContext()->setContextProperty(QStringLiteral("theme"), &theme);
        engine.rootContext()->setContextProperty(QStringLiteral("format"), &format);
        engine.rootContext()->setContextProperty(QStringLiteral("catalog"), &f.catalog);
        engine.rootContext()->setContextProperty(QStringLiteral("history"), &f.history);
        engine.rootContext()->setContextProperty(QStringLiteral("tracking"), &tracking);
        QQmlComponent component(
            &engine, QUrl::fromLocalFile(QStringLiteral(TT_SOURCE_DIR "/Features/WorklogHistory/WorklogTimeline.qml")));
        created.reset(component.create());
        if (!created) {
            qWarning() << component.errorString();
            return;
        }
        window.resize(width, 600);
        timeline = qobject_cast<QQuickItem *>(created.get());
        timeline->setParentItem(window.contentItem());
        timeline->setSize(QSizeF(width, 600));
        window.show();
    }

    // Returns after the view has shown the model's changes: ListView lays its rows out before a frame, and a delegate
    // it drops is deleted when its deferred deletion runs.
    void showNextFrame() {
        QSignalSpy shown(&window, &QQuickWindow::frameSwapped);
        window.update();
        QVERIFY(shown.wait());
        QCoreApplication::sendPostedEvents(nullptr, QEvent::DeferredDelete);
    }
};

// The hour labels of the axis that are shown, left to right, as scene rectangles.
void collectHourLabels(QQuickItem *item, QQuickItem *root, QList<QRectF> &labels) {
    static const QRegularExpression hour(QStringLiteral("^\\d\\d$"));
    if (item->isVisible() && item->inherits("QQuickText") && hour.match(item->property("text").toString()).hasMatch()) {
        labels.append(QRectF(item->mapToItem(root, QPointF(0, 0)), QSizeF(item->property("contentWidth").toDouble(),
                                                                          item->property("contentHeight").toDouble())));
    }
    for (QQuickItem *child : item->childItems()) {
        collectHourLabels(child, root, labels);
    }
}

QList<QRectF> hourLabels(QQuickItem *timeline) {
    QList<QRectF> labels;
    collectHourLabels(timeline, timeline, labels);
    std::sort(labels.begin(), labels.end(), [](const QRectF &a, const QRectF &b) { return a.x() < b.x(); });
    return labels;
}

} // namespace

// Loads the real WorklogTimeline.qml with the real stores, so the test sees what the view
// does with a model update: keep the row's delegate or recreate it.
class WorklogTimelineViewTests : public QObject {
    Q_OBJECT
private slots:
    void anOpenRowMenuStaysOpenWhileTheRunningWorklogGrows() {
        WorklogFixture f;
        f.showHistory({WorklogFixture::worklog(w2, "2026-11-20T11:00:00.000Z"),
                       WorklogFixture::worklog(w1, "2026-11-20T08:00:00.000Z", "2026-11-20T09:00:00.000Z")});
        TimelineView view(f);
        QVERIFY(view.timeline);
        QQuickItem *timeline = view.timeline;

        QTRY_VERIFY(rowItem(timeline, w1 + QStringLiteral("@2026-11-20")));
        const QPointer<QQuickItem> closed = rowItem(timeline, w1 + QStringLiteral("@2026-11-20"));
        const QPointer<QQuickItem> running = rowItem(timeline, w2 + QStringLiteral("@2026-11-20"));
        QVERIFY(running);
        const QPointer<QObject> menu = menuOf(closed);
        QVERIFY(menu);
        QVERIFY(QMetaObject::invokeMethod(menu, "open"));
        QTRY_VERIFY(menu->property("opened").toBool());
        const double runningEnd = running->property("to").toDouble();

        // One minute later the running bar grows, which updates the timeline model. A view
        // that recreated its rows would delete the old delegates.
        f.now = f.now.addSecs(60);
        f.clock.tick();
        view.showNextFrame();

        QVERIFY(closed);
        QVERIFY(menu);
        QVERIFY(menu->property("opened").toBool());
        QCOMPARE(rowItem(timeline, w1 + QStringLiteral("@2026-11-20")), closed.data());
        // The running row is the same delegate with the new end.
        QVERIFY(running);
        QVERIFY(running->property("to").toDouble() > runningEnd);
    }

    // The view binds the task color to theme.dark, so a switch to a light theme while the
    // app runs gives the bars the light appearance's color.
    void theTaskColorFollowsASwitchToALightTheme() {
        WorklogFixture f;
        f.showHistory({});
        TimelineView view(f);
        QVERIFY(view.timeline);
        QCOMPARE(view.timeline->property("taskColor").value<QColor>(),
                 TaskColor::colorFor(QStringLiteral("task-a"), true));

        const QString colors = view.state.path() + QStringLiteral("/theme/colors.toml");
        QDir().mkpath(QFileInfo(colors).absolutePath());
        QFile file(colors);
        QVERIFY(file.open(QIODevice::WriteOnly));
        file.write("mode = \"light\"\n");
        file.close();
        view.theme.reload();

        QCOMPARE(view.timeline->property("taskColor").value<QColor>(),
                 TaskColor::colorFor(QStringLiteral("task-a"), false));
    }

    void anotherTaskShowsNoRowOfThePreviousTask() {
        WorklogFixture f;
        const QJsonObject older = WorklogFixture::worklog(w1, "2026-10-02T09:00:00.000Z", "2026-10-02T10:00:00.000Z");
        f.showHistory({older});
        TimelineView view(f);
        QVERIFY(view.timeline);
        const QString olderKey = w1 + QStringLiteral("@2026-10-02");
        QTRY_VERIFY(rowItem(view.timeline, olderKey));

        // A start today puts a new day and its row above the older worklog, and the stop updates it.
        f.history.reload();
        f.gateway.respond(QStringLiteral("history"),
                          page({WorklogFixture::worklog(w2, "2026-11-20T11:59:00.000Z"), older}));
        QTRY_VERIFY(rowItem(view.timeline, w2 + QStringLiteral("@2026-11-20")));
        f.history.reload();
        f.gateway.respond(
            QStringLiteral("history"),
            page({WorklogFixture::worklog(w2, "2026-11-20T11:59:00.000Z", "2026-11-20T11:59:30.000Z"), older}));
        view.showNextFrame();

        // The other task has no worklogs, so none of the rows above may stay.
        f.catalog.select(QStringLiteral("task-b"));
        f.gateway.respond(QStringLiteral("history"), page({}));
        view.showNextFrame();

        QCOMPARE(rowItem(view.timeline, olderKey), nullptr);
        QCOMPARE(rowItem(view.timeline, w2 + QStringLiteral("@2026-11-20")), nullptr);
    }

    void hourLabelsOfALongDayDoNotOverlapInANarrowWindow() {
        WorklogFixture f;
        f.showHistory({WorklogFixture::worklog(w2, "2026-11-20T15:00:00.000Z", "2026-11-20T16:00:00.000Z"),
                       WorklogFixture::worklog(w1, "2026-11-20T06:00:00.000Z", "2026-11-20T07:00:00.000Z")});
        // The smallest window is 640 px wide and gives the timeline about 400 px.
        TimelineView view(f, 400);
        QVERIFY(view.timeline);
        QTRY_VERIFY(rowItem(view.timeline, w1 + QStringLiteral("@2026-11-20")));

        const QList<QRectF> labels = hourLabels(view.timeline);
        QVERIFY(labels.size() >= 2);
        for (int i = 1; i < labels.size(); ++i) {
            QVERIFY2(labels[i - 1].right() < labels[i].left(),
                     qPrintable(QStringLiteral("label %1 overlaps label %2").arg(i - 1).arg(i)));
        }
    }

    void everyHourIsLabelledWhenThereIsRoom() {
        WorklogFixture f;
        f.showHistory({WorklogFixture::worklog(w2, "2026-11-20T15:00:00.000Z", "2026-11-20T16:00:00.000Z"),
                       WorklogFixture::worklog(w1, "2026-11-20T06:00:00.000Z", "2026-11-20T07:00:00.000Z")});
        TimelineView view(f, 1600);
        QVERIFY(view.timeline);
        QTRY_VERIFY(rowItem(view.timeline, w1 + QStringLiteral("@2026-11-20")));

        const int span = f.history.axisEndHour() - f.history.axisStartHour();
        QCOMPARE(hourLabels(view.timeline).size(), span + 1);
    }

    void theSelectedRowScrollsIntoView() {
        WorklogFixture f;
        // One worklog an hour, newest first, over two days: far more rows than the view shows.
        QList<QJsonObject> worklogs;
        QString lastKey;
        for (int hour = 0; hour < 40; ++hour) {
            const QDateTime start = f.now.addSecs(-3600LL * (hour + 1));
            const QString id = QStringLiteral("00000000-0000-7000-8000-%1").arg(hour + 100, 12, 10, QLatin1Char('0'));
            worklogs.append(WorklogFixture::worklog(id, start.toString(Qt::ISODateWithMs),
                                                    start.addSecs(1800).toString(Qt::ISODateWithMs)));
            lastKey = id + QLatin1Char('@') + start.toTimeZone(QTimeZone::LocalTime).date().toString(Qt::ISODate);
        }
        f.showHistory(worklogs);
        TimelineView view(f);
        QVERIFY(view.timeline);
        QTRY_VERIFY(f.history.timeline()->entryKeys().contains(lastKey));
        QCOMPARE(rowItem(view.timeline, lastKey), nullptr);

        view.timeline->setProperty("selectedKey", lastKey);

        QTRY_VERIFY(rowItem(view.timeline, lastKey));
        QQuickItem *row = rowItem(view.timeline, lastKey);
        const QPointF top = row->mapToItem(view.timeline, QPointF(0, 0));
        QVERIFY(top.y() >= 0);
        QVERIFY(top.y() + row->height() <= view.timeline->height());
    }
};

REGISTER_TEST(WorklogTimelineViewTests)
#include "WorklogTimelineViewTests.moc"
