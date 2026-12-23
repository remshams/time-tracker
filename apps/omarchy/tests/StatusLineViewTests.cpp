#include <QQmlComponent>
#include <QQmlContext>
#include <QQmlEngine>
#include <QQuickItem>
#include <QQuickWindow>
#include <QSettings>
#include <QTemporaryDir>
#include <QTest>

#include "FakeTrackerGateway.h"
#include "Features/Connection/ConnectionStore.h"
#include "Features/TaskCatalog/TaskCatalogStore.h"
#include "Features/Tracking/TrackingStore.h"
#include "Shared/Theme.h"
#include "TestRegistry.h"
#include "TestSupport.h"

using namespace TestSupport;

namespace {

TaskItem task(const QString &id, const QString &name, bool archived = false) {
    TaskItem item;
    item.id = id;
    item.name = name;
    item.archived = archived;
    return item;
}

// The actions of the key hints at or below `item` that are shown.
void collectHints(const QQuickItem *item, QStringList &actions) {
    if (item->property("keys").isValid() && item->property("action").isValid() && item->isVisible()) {
        actions.append(item->property("action").toString());
    }
    const QList<QQuickItem *> children = item->childItems();
    for (const QQuickItem *child : children) {
        collectHints(child, actions);
    }
}

// The real StatusLine.qml with the real stores. The window passes the focused pane and the
// selected worklog in, so the tests set both.
struct StatusLineView {
    FakeTrackerGateway gateway;
    TestClock clock;
    TaskCatalogStore catalog{clock.clock()};
    TrackingStore tracking{&gateway, clock.clock()};
    QTemporaryDir state;
    QSettings settings{state.filePath(QStringLiteral("settings.ini")), QSettings::IniFormat};
    ConnectionStore connection{&gateway, &settings};
    Theme theme{state.path(), 4};
    QQmlEngine engine;
    QQuickWindow window;
    std::unique_ptr<QObject> created;
    QQuickItem *statusLine = nullptr;

    explicit StatusLineView(const QList<TaskItem> &tasks) {
        catalog.accept(tasks);
        tracking.accept(std::nullopt);
        engine.rootContext()->setContextProperty(QStringLiteral("theme"), &theme);
        engine.rootContext()->setContextProperty(QStringLiteral("catalog"), &catalog);
        engine.rootContext()->setContextProperty(QStringLiteral("tracking"), &tracking);
        engine.rootContext()->setContextProperty(QStringLiteral("connection"), &connection);
        QQmlComponent component(&engine, QUrl::fromLocalFile(QStringLiteral(TT_SOURCE_DIR "/App/StatusLine.qml")));
        created.reset(component.create());
        if (!created) {
            qWarning() << component.errorString();
            return;
        }
        window.resize(1200, 100);
        statusLine = qobject_cast<QQuickItem *>(created.get());
        statusLine->setParentItem(window.contentItem());
        statusLine->setWidth(1200);
        window.show();
    }

    // The window's history pane has the keyboard, with `worklogId` selected or nothing.
    void focusHistory(const QString &worklogId = QString()) {
        statusLine->setProperty("selectedWorklogId", worklogId);
        statusLine->setProperty("historyFocused", true);
    }

    // The shown hints, left to right.
    QStringList hints() const {
        QStringList actions;
        collectHints(statusLine, actions);
        return actions;
    }
};

} // namespace

// The status line offers only the keys that do something in the current state.
class StatusLineViewTests : public QObject {
    Q_OBJECT
private slots:
    void anActiveTaskOffersTheTaskKeys() {
        StatusLineView view({task(QStringLiteral("a"), QStringLiteral("Alpha"))});
        QVERIFY(view.statusLine);
        QCOMPARE(view.hints(), (QStringList{"start", "new", "rename", "archive", "filter", "all keys"}));
    }

    // Rename works on archived tasks too; start doesn't.
    void anArchivedTaskOffersUnarchiveButNotStart() {
        StatusLineView view({task(QStringLiteral("a"), QStringLiteral("Alpha"), true)});
        QVERIFY(view.statusLine);
        view.catalog.setArchivedTab(true);
        QCOMPARE(view.hints(), (QStringList{"new", "rename", "unarchive", "filter", "all keys"}));
    }

    void anEmptyWorklogPaneOffersNoWorklogOrTaskKeys() {
        StatusLineView view({task(QStringLiteral("a"), QStringLiteral("Alpha"))});
        QVERIFY(view.statusLine);
        view.focusHistory();
        QCOMPARE(view.hints(), (QStringList{"start", "all keys"}));
    }

    void aSelectedWorklogOffersTheWorklogKeys() {
        StatusLineView view({task(QStringLiteral("a"), QStringLiteral("Alpha"))});
        QVERIFY(view.statusLine);
        view.focusHistory(w1);
        QCOMPARE(view.hints(), (QStringList{"start", "edit times", "move", "split", "delete", "all keys"}));
    }

    void noSelectedTaskHidesStartAndRename() {
        // The only task is archived, so the Active tab selects nothing.
        StatusLineView view({task(QStringLiteral("a"), QStringLiteral("Alpha"), true)});
        QVERIFY(view.statusLine);
        QCOMPARE(view.hints(), (QStringList{"new", "filter", "all keys"}));
    }
};

REGISTER_TEST(StatusLineViewTests)
#include "StatusLineViewTests.moc"
