#include <QPointer>
#include <QQmlComponent>
#include <QQmlContext>
#include <QQmlEngine>
#include <QQuickItem>
#include <QQuickWindow>
#include <QTemporaryDir>
#include <QTest>

#include "Features/Tracking/TrackingStore.h"
#include "Shared/Format.h"
#include "Shared/Theme.h"
#include "TestRegistry.h"
#include "WorklogFixture.h"

using namespace TestSupport;

namespace {

// The delegate item whose `rowKey` is `key`, searched through the visual tree.
QQuickItem *rowItem(QQuickItem *item, const QString &key) {
    if (item->property("rowKey").toString() == key && item->property("startLabel").isValid()) {
        return item;
    }
    const QList<QQuickItem *> children = item->childItems();
    for (QQuickItem *child : children) {
        if (QQuickItem *found = rowItem(child, key)) {
            return found;
        }
    }
    return nullptr;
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

} // namespace

// Loads the real WorklogTimeline.qml with the real stores, so the test sees what the view
// does with a model update: keep the row's delegate or recreate it.
class WorklogTimelineViewTests : public QObject {
    Q_OBJECT
private slots:
    void anOpenRowMenuStaysOpenWhileTheRunningWorklogGrows() {
        WorklogFixture f;
        TrackingStore tracking(&f.gateway, &f.clock);
        Format format;
        QTemporaryDir state;
        Theme theme(state.path(), 4);
        f.showHistory({WorklogFixture::worklog(w2, "2026-11-20T11:00:00.000Z"),
                       WorklogFixture::worklog(w1, "2026-11-20T08:00:00.000Z", "2026-11-20T09:00:00.000Z")});

        QQmlEngine engine;
        engine.rootContext()->setContextProperty(QStringLiteral("theme"), &theme);
        engine.rootContext()->setContextProperty(QStringLiteral("format"), &format);
        engine.rootContext()->setContextProperty(QStringLiteral("catalog"), &f.catalog);
        engine.rootContext()->setContextProperty(QStringLiteral("history"), &f.history);
        engine.rootContext()->setContextProperty(QStringLiteral("tracking"), &tracking);
        QQmlComponent component(
            &engine, QUrl::fromLocalFile(QStringLiteral(TT_SOURCE_DIR "/Features/WorklogHistory/WorklogTimeline.qml")));
        std::unique_ptr<QObject> created(component.create());
        QVERIFY2(created, qPrintable(component.errorString()));
        QQuickWindow window;
        window.resize(800, 600);
        auto *timeline = qobject_cast<QQuickItem *>(created.get());
        timeline->setParentItem(window.contentItem());
        timeline->setSize(QSizeF(800, 600));
        window.show();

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
        // that recreated its rows would delete the old delegates on the next event loop pass.
        f.now = f.now.addSecs(60);
        f.clock.tick();
        QTest::qWait(50);

        QVERIFY(closed);
        QVERIFY(menu);
        QVERIFY(menu->property("opened").toBool());
        QCOMPARE(rowItem(timeline, w1 + QStringLiteral("@2026-11-20")), closed.data());
        // The running row is the same delegate with the new end.
        QVERIFY(running);
        QVERIFY(running->property("to").toDouble() > runningEnd);
    }
};

REGISTER_TEST(WorklogTimelineViewTests)
#include "WorklogTimelineViewTests.moc"
