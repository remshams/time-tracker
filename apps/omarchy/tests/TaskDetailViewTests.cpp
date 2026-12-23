#include <QQmlComponent>
#include <QQmlContext>
#include <QQmlEngine>
#include <QQuickItem>
#include <QQuickWindow>
#include <QTemporaryDir>
#include <QTest>

#include "Features/DailyTotals/DailyTotalsStore.h"
#include "Features/Tracking/TrackingStore.h"
#include "Shared/Format.h"
#include "Shared/Theme.h"
#include "TestRegistry.h"
#include "ViewSupport.h"
#include "WorklogFixture.h"

using namespace TestSupport;

namespace {

// The real TaskDetail.qml with the real stores in a shown window.
struct TaskDetailView {
    WorklogFixture &f;
    TrackingStore tracking{&f.gateway, &f.clock};
    DailyTotalsStore totals{&f.catalog, &tracking, &f.clock};
    Format format;
    QTemporaryDir state;
    Theme theme{state.path(), 4};
    QQmlEngine engine;
    std::unique_ptr<QObject> created;
    QQuickWindow window;
    QQuickItem *detail = nullptr;

    explicit TaskDetailView(WorklogFixture &fixture) : f(fixture) {
        engine.rootContext()->setContextProperty(QStringLiteral("theme"), &theme);
        engine.rootContext()->setContextProperty(QStringLiteral("format"), &format);
        engine.rootContext()->setContextProperty(QStringLiteral("catalog"), &f.catalog);
        engine.rootContext()->setContextProperty(QStringLiteral("history"), &f.history);
        engine.rootContext()->setContextProperty(QStringLiteral("tracking"), &tracking);
        engine.rootContext()->setContextProperty(QStringLiteral("totals"), &totals);
        QQmlComponent component(
            &engine, QUrl::fromLocalFile(QStringLiteral(TT_SOURCE_DIR "/Features/WorklogHistory/TaskDetail.qml")));
        created.reset(component.create());
        if (!created) {
            qWarning() << component.errorString();
            return;
        }
        window.resize(800, 600);
        detail = qobject_cast<QQuickItem *>(created.get());
        detail->setParentItem(window.contentItem());
        detail->setSize(QSizeF(800, 600));
        window.show();
    }

    // Moves the selection like the window's j and k keys.
    void moveSelection(int step) { QMetaObject::invokeMethod(detail, "moveWorklogSelection", Q_ARG(QVariant, step)); }

    QString selectedKey() const { return detail->property("selectedKey").toString(); }

    // The shown row with `key`, when it is marked as selected.
    QQuickItem *selectedRow(const QString &key) const {
        return ViewSupport::findItem(detail, [&key](const QQuickItem *item) {
            return item->property("rowKey").toString() == key && item->property("selected").toBool();
        });
    }
};

} // namespace

class TaskDetailViewTests : public QObject {
    Q_OBJECT
private slots:
    // A worklog past midnight has one row per day. When an edit removes the selected row's day,
    // the selection stays on the worklog instead of going to the row that took its place.
    void aWorklogStaysSelectedWhenAnEditMovesItsRowToAnotherDay() {
        const QJsonObject newest = WorklogFixture::worklog(w3, "2026-11-19T09:00:00.000Z", "2026-11-19T10:00:00.000Z");
        const QJsonObject oldest = WorklogFixture::worklog(w1, "2026-11-16T07:00:00.000Z", "2026-11-16T07:20:00.000Z");
        WorklogFixture f;
        // 23:30 to 00:30 local, across midnight.
        f.showHistory(
            {newest, WorklogFixture::worklog(w2, "2026-11-17T22:30:00.000Z", "2026-11-17T23:30:00.000Z"), oldest});
        TaskDetailView view(f);
        QVERIFY(view.detail);
        view.moveSelection(0);
        view.moveSelection(1);
        view.moveSelection(1);
        const QString evening = w2 + QStringLiteral("@2026-11-17");
        QCOMPARE(view.selectedKey(), evening);
        QTRY_VERIFY(view.selectedRow(evening));

        // The new start, 00:05 local, lies past midnight, so the evening row goes away.
        f.history.reload();
        QVERIFY(f.gateway.respond(
            QStringLiteral("history"),
            BridgeReply::success(historyJson(
                {newest, WorklogFixture::worklog(w2, "2026-11-17T23:05:00.000Z", "2026-11-17T23:30:00.000Z"),
                 oldest}))));

        const QString morning = w2 + QStringLiteral("@2026-11-18");
        QCOMPARE(view.selectedKey(), morning);
        QCOMPARE(view.detail->property("selectedWorklogId").toString(), w2);
        QTRY_VERIFY(view.selectedRow(morning));
        QCOMPARE(view.selectedRow(morning)->property("startLabel").toString(), QStringLiteral("00:05"));
        QCOMPARE(view.selectedRow(morning)->property("endLabel").toString(), QStringLiteral("00:30"));
    }
};

REGISTER_TEST(TaskDetailViewTests)
#include "TaskDetailViewTests.moc"
