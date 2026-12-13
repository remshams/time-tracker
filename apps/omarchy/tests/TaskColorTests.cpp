#include <QTest>

#include "Shared/TaskColor.h"
#include "TestRegistry.h"

class TaskColorTests : public QObject {
    Q_OBJECT
private slots:
    // The same vectors as the macOS app, so a task keeps its color in both apps.
    void namesMatchTheMacApp() {
        QCOMPARE(TaskColor::nameFor(QStringLiteral("task-one")), QStringLiteral("dark mint"));
        QCOMPARE(TaskColor::nameFor(QStringLiteral("task-two")), QStringLiteral("dark azure"));
        QCOMPARE(TaskColor::nameFor(QString()), QStringLiteral("light mint"));
        QCOMPARE(TaskColor::nameFor(QStringLiteral("task-three")), QStringLiteral("dark mint"));
    }

    void aLightToneUsesHighValueAndMediumSaturation() {
        const QColor color = TaskColor::colorFor(QString()); // light mint, hue step 5
        QCOMPARE(color.hsvHue(), 150);
        QVERIFY(qAbs(color.hsvSaturationF() - 0.70) < 0.01);
        QVERIFY(qAbs(color.valueF() - 0.92) < 0.01);
    }

    void aDarkToneUsesLowValueAndHighSaturation() {
        const QColor color = TaskColor::colorFor(QStringLiteral("task-two")); // dark azure, hue step 7
        QCOMPARE(color.hsvHue(), 210);
        QVERIFY(qAbs(color.hsvSaturationF() - 0.90) < 0.01);
        QVERIFY(qAbs(color.valueF() - 0.62) < 0.01);
    }

    void theSameTaskKeepsItsColor() {
        QCOMPARE(TaskColor::colorFor(QStringLiteral("task-one")), TaskColor::colorFor(QStringLiteral("task-one")));
    }
};

REGISTER_TEST(TaskColorTests)
#include "TaskColorTests.moc"
