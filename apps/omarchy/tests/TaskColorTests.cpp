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

struct Vector {
    const char *taskId;
    const char *dark;
    const char *light;
};

// One task ID for each of the 24 entries, with its color on a dark and a light appearance. The macOS
// app's StatusItemTests holds the same table, so a task has one color in both apps.
const Vector sharedVectors[] = {
    {"task-3", "#ff9e96", "#d46660"},  // pale red
    {"task-20", "#ffaa66", "#cb7229"}, // pale orange
    {"task-18", "#eebc4a", "#b38400"}, // pale yellow
    {"task-31", "#c1cf5c", "#8a9513"}, // pale lime
    {"task-7", "#87dc8a", "#4ea253"},  // pale green
    {"task-24", "#3fe1bf", "#00a787"}, // pale mint
    {"task-21", "#00ddef", "#00a3b4"}, // pale cyan
    {"task-35", "#58d2ff", "#0098d4"}, // pale azure
    {"task-30", "#98c2ff", "#6288e1"}, // pale blue
    {"task-0", "#cbb1ff", "#9379d7"},  // pale violet
    {"task-25", "#f2a3f6", "#b66cbb"}, // pale magenta
    {"task-22", "#ff9cc9", "#cc6490"}, // pale pink
    {"task-34", "#e2726b", "#a43b38"}, // deep red
    {"task-4", "#d97e38", "#9d4700"},  // deep orange
    {"task-1", "#c09000", "#875a00"},  // deep yellow
    {"task-26", "#96a228", "#626b00"}, // deep lime
    {"task-23", "#5bae5f", "#1e7729"}, // deep green
    {"task-8", "#00b393", "#007b5f"},  // deep mint
    {"task-5", "#00b0c1", "#007789"},  // deep cyan
    {"task-2", "#16a4e2", "#006da6"},  // deep azure
    {"task-27", "#6d95ee", "#3b5eb2"}, // deep blue
    {"task-19", "#9f85e5", "#6a4fa9"}, // deep violet
    {"task-9", "#c378c7", "#8a428e"},  // deep magenta
    {"task-6", "#da709d", "#9d3a67"},  // deep pink
};
} // namespace

class TaskColorTests : public QObject {
    Q_OBJECT
private slots:
    void colorsMatchTheMacAppInBothAppearances() {
        for (const Vector &vector : sharedVectors) {
            compareChannels(TaskColor::colorFor(QString::fromLatin1(vector.taskId), true),
                            QString::fromLatin1(vector.dark));
            compareChannels(TaskColor::colorFor(QString::fromLatin1(vector.taskId), false),
                            QString::fromLatin1(vector.light));
        }
    }
};

REGISTER_TEST(TaskColorTests)
#include "TaskColorTests.moc"
