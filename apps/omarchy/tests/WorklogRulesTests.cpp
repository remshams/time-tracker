#include <QJsonObject>
#include <QScopeGuard>
#include <QTest>
#include <QTimeZone>
#include <ctime>

#include "Bridge/WorklogRules.h"
#include "TestRegistry.h"

class WorklogRulesTests : public QObject {
    Q_OBJECT

    // Runs `body` while TZ holds `zone`.
    template <typename Body> static auto inZone(const char *zone, Body body) {
        const QByteArray previous = qgetenv("TZ");
        const auto restore = qScopeGuard([&] {
            qputenv("TZ", previous);
            tzset();
        });
        qputenv("TZ", zone);
        tzset();
        return body();
    }

    // The zone the core sees while TZ holds `zone`.
    static QString zoneFor(const char *zone) { return inZone(zone, &WorklogRules::localTimeZone); }

    // A correction preview that moves the start to 14:00 on November 19 in the local zone.
    static BridgeReply previewStartAtTwoPm(const char *zone) {
        return inZone(zone, [] {
            return WorklogRules::previewCorrection({
                {QStringLiteral("originalStart"), QStringLiteral("2026-11-19T07:00:00Z")},
                {QStringLiteral("originalEnd"), QStringLiteral("2026-11-19T10:00:00Z")},
                {QStringLiteral("start"), QJsonObject{{QStringLiteral("date"), QStringLiteral("2026-11-19")},
                                                      {QStringLiteral("time"), QStringLiteral("14:00")}}},
                {QStringLiteral("end"), QJsonValue::Null},
                {QStringLiteral("timeZone"), WorklogRules::localTimeZone()},
                {QStringLiteral("now"), QStringLiteral("2026-11-19T12:00:00Z")},
            });
        });
    }

private slots:
    void anIanaZoneKeepsItsName() { QCOMPARE(zoneFor("Europe/Berlin"), QStringLiteral("Europe/Berlin")); }

    // POSIX rules count west of UTC as positive, like the Etc/GMT names.
    void aZoneWithoutAnIanaNameBecomesAFixedZoneWithItsOffset() {
        QCOMPARE(zoneFor("XYZ-3"), QStringLiteral("Etc/GMT-3"));
        QCOMPARE(zoneFor("XYZ5"), QStringLiteral("Etc/GMT+5"));
    }

    void anOffsetOfZeroBecomesUtc() { QCOMPARE(zoneFor("XYZ0"), QStringLiteral("UTC")); }

    void anOffsetOfPartHoursBecomesANamedZoneWithThatOffsetAllYear() {
        const QTimeZone zone(zoneFor("XYZ-5:30").toUtf8());
        QVERIFY(zone.isValid());
        const QDateTime now = QDateTime::currentDateTimeUtc();
        QCOMPARE(zone.standardTimeOffset(now), 5 * 3600 + 30 * 60);
        QCOMPARE(zone.offsetFromUtc(now), 5 * 3600 + 30 * 60);
        QVERIFY(!zone.nextTransition(now).atUtc.isValid());
    }

    // 14:00 at UTC+05:30 is 08:30 UTC, not 14:00 UTC.
    void localFieldsInAPartHourZoneSaveTheLocalInstant() {
        const BridgeReply reply = previewStartAtTwoPm("XYZ-5:30");
        QVERIFY2(reply.ok, qPrintable(reply.error));
        QCOMPARE(reply.data.toObject().value(QStringLiteral("start")).toString(),
                 QStringLiteral("2026-11-19T08:30:00.000000Z"));
    }

    // No named zone is 5 hours 17 minutes ahead, so the rules refuse instead of guessing.
    void anOffsetNoNamedZoneHasFailsInsteadOfReadingUtc() {
        const BridgeReply reply = previewStartAtTwoPm("XYZ-5:17");
        QVERIFY(!reply.ok);
        QCOMPARE(reply.error, QStringLiteral("Invalid time zone"));
    }
};

REGISTER_TEST(WorklogRulesTests)
#include "WorklogRulesTests.moc"
