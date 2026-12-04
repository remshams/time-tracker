#include <QTest>

#include "Features/DailyNotes/DailyNoteCopy.h"
#include "TestRegistry.h"

namespace {

// Seconds of a duration, in 64 bits from the start.
constexpr qint64 duration(qint64 hours, qint64 minutes, qint64 seconds = 0) {
    return hours * 3600 + minutes * 60 + seconds;
}

const QString review = QStringLiteral("Review");

} // namespace

// The copy format shared with the macOS app. The cases under "Shared cases" are the ones in the
// "Copy cases" section of docs/architecture/adr/0047-keep-a-daily-note-per-task-and-local-date.md,
// which is the source for both clients: change them there first.
class DailyNoteCopyTests : public QObject {
    Q_OBJECT
private slots:
    // Shared cases: the rounding table.
    void roundedDuration_data() {
        QTest::addColumn<qint64>("seconds");
        QTest::addColumn<QString>("expected");
        QTest::newRow("0 s") << qint64{0} << QStringLiteral("0m");
        QTest::newRow("7 m 29 s") << duration(0, 7, 29) << QStringLiteral("0m");
        QTest::newRow("7 m 30 s") << duration(0, 7, 30) << QStringLiteral("15m");
        QTest::newRow("45 m") << duration(0, 45) << QStringLiteral("45m");
        QTest::newRow("1 h 22 m 30 s") << duration(1, 22, 30) << QStringLiteral("1h 30m");
        QTest::newRow("2 h") << duration(2, 0) << QStringLiteral("2h 0m");
        QTest::newRow("3 h 14 m 42 s") << duration(3, 14, 42) << QStringLiteral("3h 15m");
    }
    void roundedDuration() {
        QFETCH(qint64, seconds);
        QFETCH(QString, expected);
        QCOMPARE(DailyNoteCopy::roundedDuration(seconds), expected);
    }

    // Shared cases: the row table.
    void row_data() {
        QTest::addColumn<QString>("taskName");
        QTest::addColumn<QString>("note");
        QTest::addColumn<QString>("expected");
        QTest::newRow("a line break quotes the note") << review << QStringLiteral("Fixed tests\nWrote docs")
                                                      << QStringLiteral("Review\t1h 30m\t\"Fixed tests\nWrote docs\"");
        QTest::newRow("tabs become spaces")
            << QStringLiteral("A\tB") << QStringLiteral("x\ty") << QStringLiteral("A B\t1h 30m\tx y");
        QTest::newRow("no note") << review << QString() << QStringLiteral("Review\t1h 30m\t");
        QTest::newRow("a double quote is doubled")
            << review << QStringLiteral("Said \"hi\"") << QStringLiteral("Review\t1h 30m\t\"Said \"\"hi\"\"\"");
    }
    void row() {
        QFETCH(QString, taskName);
        QFETCH(QString, note);
        QFETCH(QString, expected);
        QCOMPARE(DailyNoteCopy::row({taskName, duration(1, 22, 30), note}), expected);
    }

    // Shared cases: an empty line stays an empty line inside the quotes.
    void anEmptyLineStaysInsideTheQuotes() {
        QCOMPARE(DailyNoteCopy::row({review, duration(1, 22, 30), QStringLiteral("Fixed tests\n\nWrote docs")}),
                 QStringLiteral("Review\t1h 30m\t\"Fixed tests\n\nWrote docs\""));
    }

    // Shared cases: rows are joined with a line break, without a trailing one.
    void rowsAreJoinedWithoutATrailingLineBreak() {
        QCOMPARE(DailyNoteCopy::rows({{review, duration(1, 22, 30), QStringLiteral("Fixed tests")},
                                      {QStringLiteral("Planning"), duration(0, 45), QString()}}),
                 QStringLiteral("Review\t1h 30m\tFixed tests\nPlanning\t45m\t"));
        QCOMPARE(DailyNoteCopy::rows({}), QString());
    }

    // Cases only this client has.
    void negativeSecondsCountAsZero() {
        QCOMPARE(DailyNoteCopy::roundedDuration(-600), QStringLiteral("0m"));
        QCOMPARE(DailyNoteCopy::roundedSeconds(-1), qint64{0});
    }

    void roundingUpCanReachTheHour() {
        QCOMPARE(DailyNoteCopy::roundedDuration(duration(0, 52, 30)), QStringLiteral("1h 0m"));
    }

    void roundedSecondsMatchTheShownDuration() {
        QCOMPARE(DailyNoteCopy::roundedSeconds(duration(3, 14, 42)), duration(3, 15));
        QCOMPARE(DailyNoteCopy::roundedSeconds(duration(0, 7, 29)), qint64{0});
    }

    void windowsLineEndingsBecomeOneLineBreak() {
        QCOMPARE(DailyNoteCopy::row({review, duration(0, 45), QStringLiteral("Moved\r\nFixed")}),
                 QStringLiteral("Review\t45m\t\"Moved\nFixed\""));
    }

    void quotesInTheTaskNameStayAsTheyAre() {
        QCOMPARE(DailyNoteCopy::row({QStringLiteral("Fix \"login\""), duration(0, 45), QStringLiteral("Done")}),
                 QStringLiteral("Fix \"login\"\t45m\tDone"));
    }

    void lineAndParagraphSeparatorsAreLineBreaks() {
        const QString note = QStringLiteral("a") + QChar(QChar::LineSeparator) + QStringLiteral("b") +
                             QChar(QChar::ParagraphSeparator) + QStringLiteral("c");
        QCOMPARE(DailyNoteCopy::row({review, duration(0, 45), note}), QStringLiteral("Review\t45m\t\"a\nb\nc\""));
    }

    void tabsBecomeSpacesBeforeTheNoteIsQuoted() {
        QCOMPARE(DailyNoteCopy::row({review, duration(0, 45), QStringLiteral("x\ty\nz")}),
                 QStringLiteral("Review\t45m\t\"x y\nz\""));
        QCOMPARE(DailyNoteCopy::row({review, duration(0, 45), QStringLiteral("x\ty")}),
                 QStringLiteral("Review\t45m\tx y"));
    }

    void aNoteOfOnlyAQuoteIsQuoted() {
        QCOMPARE(DailyNoteCopy::row({review, duration(0, 45), QStringLiteral("\"")}),
                 QStringLiteral("Review\t45m\t\"\"\"\""));
    }
};

REGISTER_TEST(DailyNoteCopyTests)
#include "DailyNoteCopyTests.moc"
