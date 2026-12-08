#include <QQmlComponent>
#include <QQmlContext>
#include <QQmlEngine>
#include <QQuickItem>
#include <QQuickWindow>
#include <QTemporaryDir>
#include <QTest>

#include "Shared/Theme.h"
#include "TestRegistry.h"

namespace {

// The smallest window the app allows (Tokens.size.minimumWindowWidth and minimumWindowHeight).
constexpr int minimumWidth = 640;
constexpr int minimumHeight = 420;

QQuickItem *buttonNamed(QQuickItem *item, const QString &text) {
    if (item->inherits("QQuickAbstractButton") && item->property("text").toString() == text) {
        return item;
    }
    const QList<QQuickItem *> children = item->childItems();
    for (QQuickItem *child : children) {
        if (QQuickItem *found = buttonNamed(child, text)) {
            return found;
        }
    }
    return nullptr;
}

bool insideWindow(const QQuickItem *item) {
    const QRectF rect = item->mapRectToScene(QRectF(0, 0, item->width(), item->height()));
    return rect.left() >= 0 && rect.top() >= 0 && rect.right() <= minimumWidth && rect.bottom() <= minimumHeight;
}

// Loads `source` into a window of the app's minimum size and opens the popup it creates.
struct SmallWindow {
    QTemporaryDir state;
    Theme theme{state.path(), 4};
    QQmlEngine engine;
    QQuickWindow window;
    std::unique_ptr<QObject> popup;

    explicit SmallWindow(const QByteArray &source) {
        engine.rootContext()->setContextProperty(QStringLiteral("theme"), &theme);
        window.resize(minimumWidth, minimumHeight);
        window.show();
        QQmlComponent component(&engine);
        component.setData(source, QUrl::fromLocalFile(QStringLiteral(TT_SOURCE_DIR "/App/")));
        QQmlContext *context = new QQmlContext(&engine, &engine);
        popup.reset(component.beginCreate(context));
        if (!popup) {
            qWarning() << component.errorString();
            return;
        }
        popup->setParent(window.contentItem());
        component.completeCreate();
        QMetaObject::invokeMethod(popup.get(), "open");
    }

    QQuickItem *popupItem() const { return popup->property("contentItem").value<QQuickItem *>()->parentItem(); }
};

} // namespace

// The dialogs and the key list at the app's minimum window size: nothing may end up outside it.
class DialogLayoutViewTests : public QObject {
    Q_OBJECT
private slots:
    void aTallDialogKeepsItsActionsInsideTheSmallestWindow() {
        SmallWindow small(R"(
            import QtQuick
            import QtQuick.Layouts
            import "../Shared"
            TrackerDialog {
                title: "Tall"
                Rectangle {
                    Layout.fillWidth: true
                    implicitHeight: 1000
                }
            }
        )");
        QVERIFY(small.popup);
        QTRY_VERIFY(small.popup->property("opened").toBool());
        QQuickItem *cancel = buttonNamed(small.popupItem(), QStringLiteral("Cancel"));
        QQuickItem *save = buttonNamed(small.popupItem(), QStringLiteral("Save"));
        QVERIFY(cancel);
        QVERIFY(save);
        QVERIFY(insideWindow(cancel));
        QVERIFY(insideWindow(save));
        QVERIFY(insideWindow(small.popupItem()));
    }

    void theKeyListFitsTheSmallestWindow() {
        SmallWindow small(R"(
            import QtQuick
            HelpOverlay {}
        )");
        QVERIFY(small.popup);
        QTRY_VERIFY(small.popup->property("opened").toBool());
        QVERIFY(insideWindow(small.popupItem()));
    }
};

REGISTER_TEST(DialogLayoutViewTests)
#include "DialogLayoutViewTests.moc"
