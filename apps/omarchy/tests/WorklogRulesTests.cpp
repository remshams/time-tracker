#include <QScopeGuard>
#include <QTest>
#include <ctime>

#include "Bridge/WorklogRules.h"
#include "TestRegistry.h"

class WorklogRulesTests : public QObject {
    Q_OBJECT

    // The zone the core sees while TZ holds `zone`.
    static QString zoneFor(const char *zone) {
        const QByteArray previous = qgetenv("TZ");
        const auto restore = qScopeGuard([&] {
            qputenv("TZ", previous);
            tzset();
        });
        qputenv("TZ", zone);
        tzset();
        return WorklogRules::localTimeZone();
    }

private slots:
    void anIanaZoneKeepsItsName() { QCOMPARE(zoneFor("Europe/Berlin"), QStringLiteral("Europe/Berlin")); }

    // POSIX rules count west of UTC as positive, like the Etc/GMT names.
    void aZoneWithoutAnIanaNameBecomesAFixedZoneWithItsOffset() {
        QCOMPARE(zoneFor("XYZ-3"), QStringLiteral("Etc/GMT-3"));
        QCOMPARE(zoneFor("XYZ5"), QStringLiteral("Etc/GMT+5"));
    }

    void anOffsetOfZeroOrNotWholeHoursBecomesUtc() {
        QCOMPARE(zoneFor("XYZ0"), QStringLiteral("UTC"));
        QCOMPARE(zoneFor("XYZ-5:30"), QStringLiteral("UTC"));
    }
};

REGISTER_TEST(WorklogRulesTests)
#include "WorklogRulesTests.moc"
