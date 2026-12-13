#include <QTest>

#include "Shared/TaskColor.h"
#include "TestRegistry.h"

namespace {
void compareChannels(const QColor &actual, const QString &hex) {
    const QColor expected(hex);
    QVERIFY2(qAbs(actual.red() - expected.red()) <= 1 && qAbs(actual.green() - expected.green()) <= 1 &&
                 qAbs(actual.blue() - expected.blue()) <= 1,
             qPrintable(actual.name() + QStringLiteral(" differs from ") + hex));
}
} // namespace

class TaskColorTests : public QObject {
    Q_OBJECT
private slots:
    // The same vectors as the macOS app, so a task keeps its color in both apps.
    void namesMatchTheMacApp() {
        QCOMPARE(TaskColor::nameFor(QStringLiteral("task-one")), QStringLiteral("deep mint"));
        QCOMPARE(TaskColor::nameFor(QStringLiteral("task-two")), QStringLiteral("deep azure"));
        QCOMPARE(TaskColor::nameFor(QString()), QStringLiteral("pale mint"));
        QCOMPARE(TaskColor::nameFor(QStringLiteral("task-three")), QStringLiteral("deep mint"));
    }

    void colorsOnADarkAppearanceMatchTheMacApp() {
        compareChannels(TaskColor::colorFor(QStringLiteral("task-one"), true), QStringLiteral("#00b393"));
        compareChannels(TaskColor::colorFor(QStringLiteral("task-two"), true), QStringLiteral("#16a4e2"));
        compareChannels(TaskColor::colorFor(QString(), true), QStringLiteral("#3fe1bf"));
    }

    void colorsOnALightAppearanceMatchTheMacApp() {
        compareChannels(TaskColor::colorFor(QStringLiteral("task-one"), false), QStringLiteral("#007b5f"));
        compareChannels(TaskColor::colorFor(QStringLiteral("task-two"), false), QStringLiteral("#006da6"));
        compareChannels(TaskColor::colorFor(QString(), false), QStringLiteral("#00a787"));
    }
};

REGISTER_TEST(TaskColorTests)
#include "TaskColorTests.moc"
