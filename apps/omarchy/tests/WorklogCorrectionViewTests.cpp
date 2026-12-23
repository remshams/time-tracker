#include <QQmlComponent>
#include <QQmlContext>
#include <QQmlEngine>
#include <QQuickItem>
#include <QQuickWindow>
#include <QSignalSpy>
#include <QTemporaryDir>
#include <QTest>

#include "Features/WorklogCorrection/WorklogCorrectionStore.h"
#include "Shared/Format.h"
#include "Shared/Theme.h"
#include "TestRegistry.h"
#include "ViewSupport.h"
#include "WorklogFixture.h"

using namespace TestSupport;
using ViewSupport::findItem;

namespace {

// The real WorklogCorrectionDialog.qml with the real stores, open on a worklog from 10:00 to
// 11:00 local.
struct CorrectionDialogView {
    WorklogFixture f;
    WorklogCorrectionStore correction{&f.gateway, &f.history, &f.clock};
    QTemporaryDir state;
    Theme theme{state.path(), 4};
    Format format;
    QQmlEngine engine;
    QQuickWindow window;
    std::unique_ptr<QObject> dialog;

    CorrectionDialogView() {
        f.showHistory({WorklogFixture::worklog(w1, "2026-11-20T09:00:00.000Z", "2026-11-20T10:00:00.000Z")});
        engine.rootContext()->setContextProperty(QStringLiteral("theme"), &theme);
        engine.rootContext()->setContextProperty(QStringLiteral("format"), &format);
        engine.rootContext()->setContextProperty(QStringLiteral("catalog"), &f.catalog);
        engine.rootContext()->setContextProperty(QStringLiteral("worklogCorrection"), &correction);
        window.resize(800, 600);
        window.show();
        window.requestActivate();
        QQmlComponent component(&engine, QUrl::fromLocalFile(QStringLiteral(
                                             TT_SOURCE_DIR "/Features/WorklogCorrection/WorklogCorrectionDialog.qml")));
        dialog.reset(component.beginCreate(engine.rootContext()));
        if (!dialog) {
            qWarning() << component.errorString();
            return;
        }
        dialog->setParent(window.contentItem());
        component.completeCreate();
        open();
    }

    void open() { QMetaObject::invokeMethod(dialog.get(), "openFor", Q_ARG(QVariant, w1)); }

    QQuickItem *content() const { return dialog->property("contentItem").value<QQuickItem *>()->parentItem(); }

    bool shows(const QString &text) const {
        return findItem(content(), [&text](const QQuickItem *item) {
            return item->isVisible() && item->property("text").toString() == text;
        }) != nullptr;
    }

    bool saveEnabled() const {
        QQuickItem *save = ViewSupport::buttonNamed(content(), QStringLiteral("Save"));
        return save && save->isEnabled();
    }

    // Replaces the focused field's selected text.
    void type(const QByteArray &text) {
        for (const char character : text) {
            QTest::keyClick(&window, character);
        }
    }
};

} // namespace

class WorklogCorrectionViewTests : public QObject {
    Q_OBJECT
private slots:
    void aStartAfterTheEndShowsWhyAndCannotBeSaved() {
        CorrectionDialogView view;
        QVERIFY(view.dialog);
        QTRY_VERIFY(view.dialog->property("opened").toBool());
        QVERIFY(QTest::qWaitForWindowActive(&view.window));
        QSignalSpy accepted(view.dialog.get(), SIGNAL(accepted()));

        // The start date has the focus; Tab moves to the start time and selects it.
        QTest::keyClick(&view.window, Qt::Key_Tab);
        view.type("11:30");

        QCOMPARE(view.correction.startTime(), QStringLiteral("11:30"));
        QVERIFY(view.shows(QStringLiteral("End must be after Start.")));
        QVERIFY(!view.saveEnabled());
        QTest::keyClick(&view.window, Qt::Key_Return);
        QCOMPARE(accepted.count(), 0);
        QVERIFY(view.dialog->property("opened").toBool());
        QCOMPARE(view.f.gateway.count("correctWorklog"), 0);
        QTest::keyClick(&view.window, Qt::Key_Escape);
        QTRY_VERIFY(!view.dialog->property("visible").toBool());
        QCOMPARE(view.f.gateway.count("correctWorklog"), 0);

        // With a start before the end, the same keys save.
        view.open();
        QTRY_VERIFY(view.dialog->property("opened").toBool());
        QTest::keyClick(&view.window, Qt::Key_Tab);
        view.type("09:30");
        QVERIFY(!view.shows(QStringLiteral("End must be after Start.")));
        QVERIFY(view.saveEnabled());
        QTest::keyClick(&view.window, Qt::Key_Return);
        QCOMPARE(accepted.count(), 1);
        QCOMPARE(view.f.gateway.count("correctWorklog"), 1);
    }
};

REGISTER_TEST(WorklogCorrectionViewTests)
#include "WorklogCorrectionViewTests.moc"
