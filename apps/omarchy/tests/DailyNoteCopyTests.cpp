#include <QTest>

#include "Features/DailyNotes/DailyNoteCopy.h"
#include "TestRegistry.h"

// The copy contract shared with the macOS app (ADR 0047).
class DailyNoteCopyTests : public QObject {
    Q_OBJECT
private slots:
    void roundedDuration_data() {
        QTest::addColumn<qint64>("seconds");
        QTest::addColumn<QString>("expected");
        QTest::newRow("nothing") << qint64{0} << QStringLiteral("0m");
        QTest::newRow("just under half a quarter hour") << qint64{7 * 60 + 29} << QStringLiteral("0m");
        QTest::newRow("half a quarter hour rounds up") << qint64{7 * 60 + 30} << QStringLiteral("15m");
        QTest::newRow("a half rounds away from zero") << qint64{3600 + 22 * 60 + 30} << QStringLiteral("1h 30m");
        QTest::newRow("hours and minutes") << qint64{3 * 3600 + 14 * 60 + 42} << QStringLiteral("3h 15m");
        QTest::newRow("minutes only") << qint64{45 * 60} << QStringLiteral("45m");
        QTest::newRow("whole hours keep the minutes") << qint64{2 * 3600} << QStringLiteral("2h 0m");
        QTest::newRow("rounding up reaches the hour") << qint64{52 * 60 + 30} << QStringLiteral("1h 0m");
        QTest::newRow("negative counts as zero") << qint64{-600} << QStringLiteral("0m");
    }
    void roundedDuration() {
        QFETCH(qint64, seconds);
        QFETCH(QString, expected);
        QCOMPARE(DailyNoteCopy::roundedDuration(seconds), expected);
    }

    void roundedSecondsMatchTheShownDuration() {
        QCOMPARE(DailyNoteCopy::roundedSeconds(3 * 3600 + 14 * 60 + 42), qint64{3 * 3600 + 15 * 60});
        QCOMPARE(DailyNoteCopy::roundedSeconds(7 * 60 + 29), qint64{0});
        QCOMPARE(DailyNoteCopy::roundedSeconds(-1), qint64{0});
    }

    void aRowHasThreeTabSeparatedCells() {
        QCOMPARE(DailyNoteCopy::row({QStringLiteral("Code review"), 90 * 60, QStringLiteral("Reviewed the PR")}),
                 QStringLiteral("Code review\t1h 30m\tReviewed the PR"));
    }

    void lineBreaksInTheNoteBecomeSemicolons() {
        QCOMPARE(DailyNoteCopy::row({QStringLiteral("Billing"), 45 * 60,
                                     QStringLiteral("Moved the endpoints\nFixed rounding\r\nAdded tests")}),
                 QStringLiteral("Billing\t45m\tMoved the endpoints; Fixed rounding; Added tests"));
    }

    void tabsInTheNameAndNoteBecomeOneSpace() {
        QCOMPARE(DailyNoteCopy::row({QStringLiteral("Bug\ttriage"), 15 * 60, QStringLiteral("Sorted\t\tissues")}),
                 QStringLiteral("Bug triage\t15m\tSorted  issues"));
    }

    void aMissingNoteLeavesTheThirdCellEmpty() {
        QCOMPARE(DailyNoteCopy::row({QStringLiteral("Planning"), 45 * 60, QString()}),
                 QStringLiteral("Planning\t45m\t"));
    }

    void rowsAreJoinedWithoutATrailingLineBreak() {
        QCOMPARE(DailyNoteCopy::rows({{QStringLiteral("Billing"), 3 * 3600 + 14 * 60 + 42, QStringLiteral("Moved")},
                                      {QStringLiteral("Code review"), 90 * 60, QString()}}),
                 QStringLiteral("Billing\t3h 15m\tMoved\nCode review\t1h 30m\t"));
        QCOMPARE(DailyNoteCopy::rows({}), QString());
    }

    void normalizedTrimsAndUsesNewlines() {
        QCOMPARE(DailyNoteText::normalized(QStringLiteral("  one\r\ntwo\rthree \n")),
                 QStringLiteral("one\ntwo\nthree"));
        QCOMPARE(DailyNoteText::normalized(QStringLiteral("one") + QChar(QChar::ParagraphSeparator) +
                                           QStringLiteral("two") + QChar(QChar::LineSeparator) + QStringLiteral("x")),
                 QStringLiteral("one\ntwo\nx"));
        QCOMPARE(DailyNoteText::normalized(QStringLiteral(" \n\t ")), QString());
    }

    void lengthCountsScalarsNotUtf16Units() {
        QCOMPARE(DailyNoteText::length(QStringLiteral("abc")), 3);
        // One emoji is two UTF-16 units but one scalar.
        const QString emoji = QString::fromUtf8("\xF0\x9F\x98\x80");
        QCOMPARE(emoji.size(), 2);
        QCOMPARE(DailyNoteText::length(emoji + QStringLiteral("a")), 2);
        QCOMPARE(DailyNoteText::length(QString()), 0);
    }
};

REGISTER_TEST(DailyNoteCopyTests)
#include "DailyNoteCopyTests.moc"
