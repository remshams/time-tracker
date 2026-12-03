#include <QTest>

#include "Features/DailyNotes/DailyNoteText.h"
#include "TestRegistry.h"

class DailyNoteTextTests : public QObject {
    Q_OBJECT
private slots:
    void normalizedTrimsAndUsesNewlines() {
        QCOMPARE(DailyNoteText::normalized(QStringLiteral("  one\r\ntwo\rthree \n")),
                 QStringLiteral("one\ntwo\nthree"));
        QCOMPARE(DailyNoteText::normalized(QStringLiteral(" \n\t ")), QString());
    }

    void aParagraphSeparatorBecomesANewline() {
        QCOMPARE(DailyNoteText::normalized(QStringLiteral("one") + QChar(0x2029) + QStringLiteral("two")),
                 QStringLiteral("one\ntwo"));
    }

    void aLineSeparatorBecomesANewline() {
        QCOMPARE(DailyNoteText::normalized(QStringLiteral("one") + QChar(0x2028) + QStringLiteral("two")),
                 QStringLiteral("one\ntwo"));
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

REGISTER_TEST(DailyNoteTextTests)
#include "DailyNoteTextTests.moc"
