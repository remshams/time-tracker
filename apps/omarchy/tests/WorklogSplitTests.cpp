#include <QScopeGuard>
#include <QSignalSpy>
#include <QTest>
#include <cstdlib>
#include <ctime>

#include "Features/WorklogSplit/WorklogSplitStore.h"
#include "TestRegistry.h"
#include "TestSupport.h"
#include "WorklogFixture.h"

namespace {

using TestSupport::utc;

// The test binary runs one hour ahead of UTC, so these are 09:00:30 and 10:30:45 local.
const QString startText = QStringLiteral("2026-11-20T08:00:30.250Z");
const QString endText = QStringLiteral("2026-11-20T09:30:45.500Z");

// Answers like a split the server committed: {"earlier": {...}, "later": {...}}.
BridgeReply splitSucceeded() {
    return BridgeReply::success(
        QJsonObject{{QStringLiteral("earlier"), QJsonObject()}, {QStringLiteral("later"), QJsonObject()}});
}

// A fixture with the worklogs the tests split: `w1` completed and `w2` running.
struct SplitFixture : WorklogFixture {
    WorklogSplitStore store{&gateway, &history, &clock};

    SplitFixture()
        : SplitFixture(QList<QJsonObject>{WorklogFixture::worklog("w1", startText, endText),
                                          WorklogFixture::worklog("w2", startText)}) {}

    explicit SplitFixture(const QList<QJsonObject> &worklogs) { showHistory(worklogs); }

    // Opens a worklog, turns the move on and answers the destination search.
    void openWithDestinations(const QString &worklogId = QStringLiteral("w1")) {
        QVERIFY(store.begin(worklogId));
        store.setMoving(true);
        QVERIFY(gateway.respond("moveCandidates", betaAndGamma()));
    }
};

// A fixture whose only worklog is `w1`; an empty `end` is a running one.
QList<QJsonObject> only(const QString &start, const QString &end = QString()) {
    return {WorklogFixture::worklog("w1", start, end)};
}

} // namespace

class WorklogSplitTests : public QObject {
    Q_OBJECT

private slots:
    void beginOffersTheMiddleOfACompletedWorklog() {
        SplitFixture f;
        QSignalSpy begun(&f.store, &WorklogSplitStore::begun);

        QVERIFY(f.store.begin("w1"));

        QCOMPARE(begun.count(), 1);
        QCOMPARE(f.store.sourceTaskId(), QStringLiteral("task-a"));
        QVERIFY(!f.store.running());
        QCOMPARE(f.store.start(), utc(startText));
        QCOMPARE(f.store.end(), utc(endText));
        QVERIFY(!f.store.needsDate());
        QCOMPARE(f.store.splitDate(), QStringLiteral("2026-11-20"));
        QCOMPARE(f.store.splitTime(), QStringLiteral("09:46"));
        // The middle is 08:45:37.875 UTC.
        QCOMPARE(f.store.splitAt(), utc("2026-11-20T08:46:00.000Z"));
        QVERIFY(f.store.timeZone().contains(QStringLiteral("UTC+0100")));
        QVERIFY(f.store.valid());
        QVERIFY(f.store.validationMessage().isEmpty());
        QVERIFY(f.store.canSplit());
        QVERIFY(!f.store.moving());
        QCOMPARE(f.store.movedHalf(), QStringLiteral("later"));
        QVERIFY(!f.store.pending());
        QVERIFY(f.store.error().isEmpty());
        QCOMPARE(f.gateway.count("moveCandidates"), 0);
    }

    void theDestinationSearchStartsWhenTheMoveTurnsOn() {
        SplitFixture f;
        QVERIFY(f.store.begin("w1"));
        QCOMPARE(f.gateway.count("moveCandidates"), 0);
        QVERIFY(!f.store.destination()->searching());

        f.store.setMoving(true);

        QCOMPARE(f.gateway.count("moveCandidates"), 1);
        QCOMPARE(f.gateway.lastArgs("moveCandidates"), (QStringList{"task-a", QString()}));
        QVERIFY(f.store.destination()->searching());

        f.store.setMoving(true);
        f.store.setMovedHalf("earlier");
        QCOMPARE(f.gateway.count("moveCandidates"), 1);
    }

    void turningTheMoveOffDropsTheSearch() {
        SplitFixture f;
        QVERIFY(f.store.begin("w1"));
        f.store.setMoving(true);

        f.store.setMoving(false);
        f.gateway.respond("moveCandidates", betaAndGamma());

        QVERIFY(!f.store.destination()->searching());
        QVERIFY(f.store.destination()->candidateRows().isEmpty());

        f.store.setMoving(true);
        QCOMPARE(f.gateway.count("moveCandidates"), 2);
        QVERIFY(f.store.destination()->searching());
    }

    void aDialogWithoutAMoveNeverAsksTheCore() {
        SplitFixture f;
        QVERIFY(f.store.begin("w1"));
        f.store.setSplitTime("09:30");
        f.store.setMovedHalf("earlier");
        f.store.split();
        f.store.cancel();

        QCOMPARE(f.gateway.count("moveCandidates"), 0);
    }

    void beginRefusesAWorklogThatIsNotShown() {
        SplitFixture f;

        QVERIFY(!f.store.begin("missing"));

        QVERIFY(f.store.sourceTaskId().isEmpty());
        QVERIFY(!f.store.running());
        QVERIFY(!f.store.start().isValid());
        QVERIFY(!f.store.end().isValid());
        QVERIFY(!f.store.splitAt().isValid());
        QVERIFY(!f.store.valid());
        QVERIFY(!f.store.canSplit());
        QVERIFY(f.store.validationMessage().isEmpty());
        QVERIFY(f.store.earlierRange().isEmpty());
        QVERIFY(f.store.laterRange().isEmpty());
        QCOMPARE(f.store.earlierSeconds(), qint64(0));
        QCOMPARE(f.store.laterSeconds(), qint64(0));
        f.store.split();
        QCOMPARE(f.gateway.count("splitWorklog"), 0);
        QCOMPARE(f.gateway.count("moveCandidates"), 0);
    }

    void thePreviewShowsBothHalvesWithTheirDurations() {
        SplitFixture f;
        QVERIFY(f.store.begin("w1"));

        QCOMPARE(f.store.earlierRange(), QStringLiteral("09:00 to 09:46"));
        QCOMPARE(f.store.laterRange(), QStringLiteral("09:46 to 10:30"));
        QCOMPARE(f.store.earlierSeconds(), qint64(2729));
        QCOMPARE(f.store.laterSeconds(), qint64(2685));
        QCOMPARE(f.store.earlierTaskId(), QStringLiteral("task-a"));
        QCOMPARE(f.store.laterTaskId(), QStringLiteral("task-a"));

        QSignalSpy preview(&f.store, &WorklogSplitStore::previewChanged);
        f.store.setSplitTime("09:30");

        QCOMPARE(preview.count(), 1);
        QCOMPARE(f.store.earlierRange(), QStringLiteral("09:00 to 09:30"));
        QCOMPARE(f.store.laterRange(), QStringLiteral("09:30 to 10:30"));
        QCOMPARE(f.store.earlierSeconds(), qint64(1769));
        QCOMPARE(f.store.laterSeconds(), qint64(3645));
    }

    void theMiddleRoundsToTheNearestMinute_data() {
        QTest::addColumn<QString>("start");
        QTest::addColumn<QString>("end");
        QTest::addColumn<QString>("offered");
        QTest::addColumn<bool>("splittable");

        QTest::newRow("a tie rounds up") << "2026-11-20T08:00:00.000Z" << "2026-11-20T08:03:00.000Z"
                                         << "2026-11-20T08:02:00.000Z" << true;
        QTest::newRow("just under half rounds down") << "2026-11-20T08:00:00.000Z" << "2026-11-20T08:10:59.000Z"
                                                     << "2026-11-20T08:05:00.000Z" << true;
        QTest::newRow("a short worklog around a minute")
            << "2026-11-20T08:00:50.000Z" << "2026-11-20T08:01:20.000Z" << "2026-11-20T08:01:00.000Z" << true;
        QTest::newRow("the middle rounds to the end")
            << "2026-11-20T08:00:10.000Z" << "2026-11-20T08:00:50.000Z" << "2026-11-20T08:01:00.000Z" << false;
        QTest::newRow("the middle rounds to the start")
            << "2026-11-20T08:00:10.000Z" << "2026-11-20T08:00:30.000Z" << "2026-11-20T08:00:00.000Z" << false;
        QTest::newRow("exactly one minute")
            << "2026-11-20T08:00:00.000Z" << "2026-11-20T08:01:00.000Z" << "2026-11-20T08:01:00.000Z" << false;
    }

    void theMiddleRoundsToTheNearestMinute() {
        QFETCH(QString, start);
        QFETCH(QString, end);
        QFETCH(QString, offered);
        QFETCH(bool, splittable);
        SplitFixture f(only(start, end));

        QVERIFY(f.store.begin("w1"));

        QCOMPARE(f.store.splitAt(), utc(offered));
        QCOMPARE(f.store.valid(), splittable);
        QCOMPARE(f.store.canSplit(), splittable);
        QCOMPARE(f.store.validationMessage(),
                 splittable ? QString()
                            : QStringLiteral("No full minute lies between the start and the end, so this worklog "
                                             "can't be split."));
    }

    void theSplitTimeMustLieStrictlyInside_data() {
        QTest::addColumn<QString>("time");
        QTest::addColumn<bool>("inside");

        QTest::newRow("before the start") << "08:59" << false;
        QTest::newRow("at the start") << "09:00" << false;
        QTest::newRow("the first minute") << "09:01" << true;
        QTest::newRow("the last minute") << "09:59" << true;
        QTest::newRow("at the end") << "10:00" << false;
        QTest::newRow("after the end") << "10:01" << false;
    }

    void theSplitTimeMustLieStrictlyInside() {
        QFETCH(QString, time);
        QFETCH(bool, inside);
        // 09:00 to 10:00 local.
        SplitFixture f(only("2026-11-20T08:00:00.000Z", "2026-11-20T09:00:00.000Z"));
        QVERIFY(f.store.begin("w1"));

        f.store.setSplitTime(time);

        QCOMPARE(f.store.valid(), inside);
        QCOMPARE(f.store.canSplit(), inside);
        QCOMPARE(f.store.earlierRange().isEmpty(), !inside);
        QCOMPARE(f.store.validationMessage(),
                 inside ? QString() : QStringLiteral("Choose a time from 09:01 to 09:59."));
        f.store.split();
        QCOMPARE(f.gateway.count("splitWorklog"), inside ? 1 : 0);
    }

    void secondsOfTheWorklogCountAtTheBoundaries() {
        SplitFixture f;
        QVERIFY(f.store.begin("w1"));

        // The worklog starts at 09:00:30, so 09:00 is before it and 10:30 is inside it.
        f.store.setSplitTime("09:00");
        QVERIFY(!f.store.valid());
        QCOMPARE(f.store.validationMessage(), QStringLiteral("Choose a time from 09:01 to 10:30."));
        f.store.setSplitTime("10:30");
        QVERIFY(f.store.valid());
        f.store.setSplitTime("10:31");
        QVERIFY(!f.store.valid());
    }

    void unreadableTimesBlockTheSplitAndExplain() {
        SplitFixture f;
        QVERIFY(f.store.begin("w1"));

        const QStringList badTimes = {"", "9", "9:61", "24:00", "0930"};
        for (const QString &time : badTimes) {
            f.store.setSplitTime(time);
            QVERIFY2(!f.store.splitAt().isValid(), qPrintable(time));
            QVERIFY2(!f.store.valid(), qPrintable(time));
            QVERIFY2(!f.store.canSplit(), qPrintable(time));
            QCOMPARE(f.store.validationMessage(), QStringLiteral("Enter the time as HH:MM, for example 09:30."));
            QCOMPARE(f.store.earlierSeconds(), qint64(0));
            QCOMPARE(f.store.laterSeconds(), qint64(0));
            QVERIFY(f.store.laterRange().isEmpty());
            f.store.split();
        }
        QCOMPARE(f.gateway.count("splitWorklog"), 0);

        // Hours may have one digit, and spaces around the text don't count.
        f.store.setSplitTime(" 9:30 ");
        QVERIFY(f.store.canSplit());
        QCOMPARE(f.store.splitAt(), utc("2026-11-20T08:30:00.000Z"));
    }

    void aWorklogAcrossMidnightAsksForTheDate() {
        // 23:00 on the 19th to 02:00 on the 20th, local.
        SplitFixture f(only("2026-11-19T22:00:00.000Z", "2026-11-20T01:00:00.000Z"));
        QVERIFY(f.store.begin("w1"));

        QVERIFY(f.store.needsDate());
        QCOMPARE(f.store.splitDate(), QStringLiteral("2026-11-20"));
        QCOMPARE(f.store.splitTime(), QStringLiteral("00:30"));
        QCOMPARE(f.store.earlierRange(), QStringLiteral("2026-11-19 23:00 to 2026-11-20 00:30"));

        f.store.setSplitDate("2026-11-19");
        f.store.setSplitTime("23:30");
        QVERIFY(f.store.valid());
        QCOMPARE(f.store.splitAt(), utc("2026-11-19T22:30:00.000Z"));

        f.store.setSplitTime("00:30");
        QVERIFY(!f.store.valid());
        QCOMPARE(f.store.validationMessage(),
                 QStringLiteral("Choose a time from 2026-11-19 23:01 to 2026-11-20 01:59."));

        f.store.setSplitDate("19.11.2026");
        QCOMPARE(f.store.validationMessage(),
                 QStringLiteral("Enter the date as YYYY-MM-DD and the time as HH:MM, for example 2026-11-20 and "
                                "09:30."));
    }

    void aWorklogThatEndsAtMidnightNeedsNoDate() {
        // 23:00 to 24:00 on the 19th, local.
        SplitFixture f(only("2026-11-19T22:00:00.000Z", "2026-11-19T23:00:00.000Z"));
        QVERIFY(f.store.begin("w1"));

        QVERIFY(!f.store.needsDate());
        QCOMPARE(f.store.splitDate(), QStringLiteral("2026-11-19"));
        QCOMPARE(f.store.splitTime(), QStringLiteral("23:30"));
        QVERIFY(f.store.valid());
    }

    void anUntouchedTimeInARepeatedHourKeepsTheOfferedInstant() {
        const QByteArray previousZone = qgetenv("TZ");
        qputenv("TZ", "Europe/Berlin");
        tzset();
        const auto restoreZone = qScopeGuard([previousZone] {
            qputenv("TZ", previousZone);
            tzset();
        });
        // Both times are in the second 02:00 hour of the night the clocks go back.
        SplitFixture f(only("2026-10-25T01:10:00.000Z", "2026-10-25T01:50:00.000Z"));

        QVERIFY(f.store.begin("w1"));

        QCOMPARE(f.store.splitTime(), QStringLiteral("02:30"));
        QCOMPARE(f.store.splitAt(), utc("2026-10-25T01:30:00.000Z"));
        QVERIFY(f.store.valid());
        f.store.setSplitTime("02:31");
        f.store.setSplitTime("02:30");
        QCOMPARE(f.store.splitAt(), utc("2026-10-25T01:30:00.000Z"));
    }

    void aTimeTheDaylightSavingGapSkipsCannotBeRead() {
        const QByteArray previousZone = qgetenv("TZ");
        qputenv("TZ", "Europe/Berlin");
        tzset();
        const auto restoreZone = qScopeGuard([previousZone] {
            qputenv("TZ", previousZone);
            tzset();
        });
        // 01:00 to 05:00 local on the night the clocks jump from 02:00 to 03:00.
        SplitFixture f(only("2026-03-29T00:00:00.000Z", "2026-03-29T03:00:00.000Z"));
        QVERIFY(f.store.begin("w1"));
        QVERIFY(!f.store.needsDate());

        f.store.setSplitTime("02:30");

        QVERIFY(!f.store.splitAt().isValid());
        QVERIFY(!f.store.valid());
        QVERIFY(!f.store.canSplit());
        QCOMPARE(f.store.validationMessage(), QStringLiteral("Enter the time as HH:MM, for example 09:30."));

        f.store.setSplitTime("03:30");
        QCOMPARE(f.store.splitAt(), utc("2026-03-29T01:30:00.000Z"));
        QVERIFY(f.store.valid());
        f.store.setSplitTime("01:59");
        QCOMPARE(f.store.splitAt(), utc("2026-03-29T00:59:00.000Z"));
    }

    void aRunningWorklogOffersTheCurrentMinute() {
        SplitFixture f;
        f.now = utc("2026-11-20T12:00:20.000Z");

        QVERIFY(f.store.begin("w2"));

        QVERIFY(f.store.running());
        QVERIFY(!f.store.end().isValid());
        QVERIFY(!f.store.needsDate());
        QCOMPARE(f.store.splitTime(), QStringLiteral("13:00"));
        QCOMPARE(f.store.splitAt(), utc("2026-11-20T12:00:00.000Z"));
        QCOMPARE(f.store.earlierRange(), QStringLiteral("09:00 to 13:00"));
        QCOMPARE(f.store.laterRange(), QStringLiteral("13:00 to now"));
        QCOMPARE(f.store.earlierSeconds(), qint64(14369));
        QCOMPARE(f.store.laterSeconds(), qint64(20));
        QVERIFY(f.store.canSplit());
    }

    void atAnExactMinuteTheRunningWorklogOffersTheOneBefore() {
        SplitFixture f; // Now is 12:00:00 UTC.

        QVERIFY(f.store.begin("w2"));

        QCOMPARE(f.store.splitTime(), QStringLiteral("12:59"));
        QVERIFY(f.store.valid());
    }

    void aRunningWorklogThatJustStartedOffersTheFirstMinuteAfterTheStart() {
        SplitFixture f(only("2026-11-20T11:59:30.000Z"));
        f.now = utc("2026-11-20T11:59:40.000Z");
        QVERIFY(f.store.begin("w1"));

        QCOMPARE(f.store.splitTime(), QStringLiteral("13:00"));
        QVERIFY(!f.store.valid());
        QVERIFY(!f.store.canSplit());
        QCOMPARE(f.store.validationMessage(),
                 QStringLiteral("No full minute lies between the start and now, so this worklog can't be split yet."));
        QSignalSpy canSplitChanged(&f.store, &WorklogSplitStore::canSplitChanged);

        // The offered minute lies inside the worklog once the clock passes it, without typing.
        f.now = utc("2026-11-20T12:00:10.000Z");
        f.clock.tick();

        QCOMPARE(f.store.splitTime(), QStringLiteral("13:00"));
        QCOMPARE(f.store.splitAt(), utc("2026-11-20T12:00:00.000Z"));
        QVERIFY(f.store.valid());
        QVERIFY(f.store.validationMessage().isEmpty());
        QVERIFY(f.store.canSplit());
        QCOMPARE(canSplitChanged.count(), 1);
        QCOMPARE(f.store.earlierRange(), QStringLiteral("12:59 to 13:00"));
        QCOMPARE(f.store.laterRange(), QStringLiteral("13:00 to now"));
        QCOMPARE(f.store.laterSeconds(), qint64(10));
    }

    void aRunningPreviewFollowsTheClockAndACompletedOneDoesNot() {
        SplitFixture f;
        f.now = utc("2026-11-20T12:00:20.000Z");
        QVERIFY(f.store.begin("w2"));
        f.store.setSplitTime("13:01");
        QVERIFY(!f.store.canSplit());
        QSignalSpy preview(&f.store, &WorklogSplitStore::previewChanged);
        QSignalSpy canSplitChanged(&f.store, &WorklogSplitStore::canSplitChanged);

        f.now = utc("2026-11-20T12:01:30.000Z");
        f.clock.tick();

        QCOMPARE(preview.count(), 1);
        QCOMPARE(canSplitChanged.count(), 1);
        QVERIFY(f.store.canSplit());
        QCOMPARE(f.store.laterSeconds(), qint64(30));

        f.store.cancel();
        preview.clear();
        f.clock.tick();
        QCOMPARE(preview.count(), 0);

        QVERIFY(f.store.begin("w1"));
        preview.clear();
        f.clock.tick();
        QCOMPARE(preview.count(), 0);
    }

    void theChosenHalfMovesToTheDestination() {
        SplitFixture f;
        QVERIFY(f.store.begin("w1"));
        QSignalSpy moveChanged(&f.store, &WorklogSplitStore::moveChanged);

        f.store.setMoving(true);
        f.gateway.respond("moveCandidates", betaAndGamma());

        QCOMPARE(moveChanged.count(), 1);
        QCOMPARE(f.store.earlierTaskId(), QStringLiteral("task-a"));
        QCOMPARE(f.store.laterTaskId(), QStringLiteral("task-b"));
        QVERIFY(f.store.canSplit());

        f.store.setMovedHalf("earlier");
        QCOMPARE(moveChanged.count(), 2);
        QCOMPARE(f.store.earlierTaskId(), QStringLiteral("task-b"));
        QCOMPARE(f.store.laterTaskId(), QStringLiteral("task-a"));

        QSignalSpy preview(&f.store, &WorklogSplitStore::previewChanged);
        f.store.destination()->moveSelection(1);
        QCOMPARE(preview.count(), 1);
        QCOMPARE(f.store.earlierTaskId(), QStringLiteral("task-c"));

        f.store.setMovedHalf("sideways");
        QCOMPARE(f.store.movedHalf(), QStringLiteral("earlier"));
        QCOMPARE(moveChanged.count(), 2);

        f.store.setMoving(false);
        QCOMPARE(f.store.earlierTaskId(), QStringLiteral("task-a"));
        QCOMPARE(f.store.laterTaskId(), QStringLiteral("task-a"));
    }

    void aMovingSplitWaitsForADestination() {
        SplitFixture f;
        QVERIFY(f.store.begin("w1"));
        QSignalSpy canSplitChanged(&f.store, &WorklogSplitStore::canSplitChanged);

        f.store.setMoving(true);

        QVERIFY(f.store.valid());
        QVERIFY(!f.store.canSplit());
        QVERIFY(f.store.laterTaskId().isEmpty());
        QCOMPARE(canSplitChanged.count(), 1);
        f.store.split();
        QCOMPARE(f.gateway.count("splitWorklog"), 0);

        f.gateway.respond("moveCandidates", betaAndGamma());
        QVERIFY(f.store.canSplit());
        QCOMPARE(canSplitChanged.count(), 2);
        QCOMPARE(f.store.laterTaskId(), QStringLiteral("task-b"));

        f.store.destination()->setQuery("zzz");
        QVERIFY(!f.store.canSplit());
        f.gateway.respond("moveCandidates", BridgeReply::success(QJsonArray()));
        QVERIFY(!f.store.canSplit());
        QVERIFY(f.store.laterTaskId().isEmpty());

        f.store.setMoving(false);
        QVERIFY(f.store.canSplit());
    }

    void aFailedSearchBlocksOnlyAMovingSplit() {
        SplitFixture f;
        QVERIFY(f.store.begin("w1"));
        f.store.setMoving(true);

        f.gateway.respond("moveCandidates", BridgeReply::failure("The tracker is unavailable"));

        QCOMPARE(f.store.destination()->error(), QStringLiteral("The tracker is unavailable"));
        QCOMPARE(f.store.error(), QStringLiteral("The tracker is unavailable"));
        QVERIFY(!f.store.canSplit());
        f.store.setMoving(false);
        QVERIFY(f.store.destination()->error().isEmpty());
        QVERIFY(f.store.error().isEmpty());
        QVERIFY(f.store.canSplit());
    }

    void aNewSearchClearsTheOldSearchError() {
        SplitFixture f;
        QVERIFY(f.store.begin("w1"));
        f.store.setMoving(true);
        f.gateway.respond("moveCandidates", BridgeReply::failure("The tracker is unavailable"));
        QCOMPARE(f.store.error(), QStringLiteral("The tracker is unavailable"));

        f.store.destination()->setQuery("be");
        f.gateway.respond("moveCandidates", betaAndGamma());

        QVERIFY(f.store.destination()->error().isEmpty());
        QVERIFY(f.store.error().isEmpty());
        QVERIFY(f.store.canSplit());
    }

    void splitSendsTheReviewedWorklogAndTheTimeAndSucceeds() {
        SplitFixture f;
        QVERIFY(f.store.begin("w1"));
        QSignalSpy completed(&f.store, &WorklogSplitStore::splitCompleted);
        QSignalSpy refresh(&f.store, &WorklogSplitStore::refreshRequested);
        QSignalSpy pendingChanged(&f.store, &WorklogSplitStore::pendingChanged);

        f.store.split();

        QCOMPARE(f.gateway.lastArgs("splitWorklog"),
                 (QStringList{"w1", "task-a", startText, endText, "2026-11-20T08:46:00.000Z", QString(), QString(),
                              "2026-11-20T12:00:00.000Z"}));
        QVERIFY(f.store.pending());
        QVERIFY(!f.store.canSplit());
        QCOMPARE(pendingChanged.count(), 1);
        f.store.split(); // A second split while one is open sends nothing.
        QCOMPARE(f.gateway.count("splitWorklog"), 1);
        QCOMPARE(completed.count(), 0);
        QCOMPARE(refresh.count(), 0);

        QVERIFY(f.gateway.respond("splitWorklog", splitSucceeded()));

        QVERIFY(!f.store.pending());
        QCOMPARE(completed.count(), 1);
        QCOMPARE(refresh.count(), 1);
        QVERIFY(f.store.error().isEmpty());
    }

    void aTypedTimeIsSent() {
        SplitFixture f;
        QVERIFY(f.store.begin("w1"));

        f.store.setSplitTime("09:30");
        f.store.split();

        QCOMPARE(f.gateway.lastArgs("splitWorklog").at(4), QStringLiteral("2026-11-20T08:30:00.000Z"));
    }

    void aMovedHalfSendsItsHalfAndDestination_data() {
        QTest::addColumn<QString>("half");
        QTest::newRow("earlier") << "earlier";
        QTest::newRow("later") << "later";
    }

    void aMovedHalfSendsItsHalfAndDestination() {
        QFETCH(QString, half);
        SplitFixture f;
        f.openWithDestinations();
        f.store.setMoving(true);
        f.store.setMovedHalf(half);
        f.store.destination()->moveSelection(1);

        f.store.split();

        QCOMPARE(f.gateway.lastArgs("splitWorklog").mid(5, 2), (QStringList{half, "task-c"}));
    }

    void aMoveThatWasTurnedOffIsNotSent() {
        SplitFixture f;
        f.openWithDestinations();
        f.store.setMoving(true);
        f.store.setMoving(false);

        f.store.split();

        QCOMPARE(f.gateway.lastArgs("splitWorklog").mid(5, 2), (QStringList{QString(), QString()}));
    }

    void aRunningWorklogSplitsWithAnEmptyExpectedEnd() {
        SplitFixture f;
        f.now = utc("2026-11-20T12:00:20.000Z");
        QVERIFY(f.store.begin("w2"));

        f.store.split();

        QCOMPARE(f.gateway.lastArgs("splitWorklog"),
                 (QStringList{"w2", "task-a", startText, QString(), "2026-11-20T12:00:00.000Z", QString(), QString(),
                              "2026-11-20T12:00:20.000Z"}));
    }

    void aRefusedSplitKeepsTheDraftAndShowsTheMessage_data() {
        QTest::addColumn<QString>("kind");
        QTest::addColumn<QString>("message");
        QTest::newRow("changed") << "worklog_changed" << "The worklog changed";
        QTest::newRow("not found") << "worklog_not_found" << "The worklog was not found";
        QTest::newRow("overlap") << "worklog_overlap" << "The worklog overlaps another one";
        QTest::newRow("destination") << "destination_unavailable" << "The destination task is unavailable";
        QTest::newRow("old server") << "general"
                                    << "The tracker server doesn't support this command. Update the server.";
        QTest::newRow("unavailable") << "unavailable" << "The tracker server is unavailable";
        QTest::newRow("protocol") << "protocol" << "The tracker server answered unexpectedly";
        QTest::newRow("conflict") << "conflict" << "Reload before changing anything else";
    }

    void aRefusedSplitKeepsTheDraftAndShowsTheMessage() {
        QFETCH(QString, kind);
        QFETCH(QString, message);
        SplitFixture f;
        f.openWithDestinations();
        f.store.setSplitTime("09:30");
        f.store.setMoving(true);
        QSignalSpy completed(&f.store, &WorklogSplitStore::splitCompleted);
        QSignalSpy refresh(&f.store, &WorklogSplitStore::refreshRequested);
        QSignalSpy errorChanged(&f.store, &WorklogSplitStore::errorChanged);

        f.store.split();
        f.gateway.respond("splitWorklog", BridgeReply::failure(message, kind));

        QCOMPARE(f.store.error(), message);
        QCOMPARE(errorChanged.count(), 1);
        QVERIFY(!f.store.pending());
        QCOMPARE(f.store.splitTime(), QStringLiteral("09:30"));
        QVERIFY(f.store.moving());
        QCOMPARE(f.store.laterTaskId(), QStringLiteral("task-b"));
        QVERIFY(f.store.canSplit());
        QCOMPARE(completed.count(), 0);
        QCOMPARE(refresh.count(), 1);

        // A new attempt clears the old message and sends the same expectations again.
        f.store.split();
        QVERIFY(f.store.error().isEmpty());
        QCOMPARE(f.gateway.count("splitWorklog"), 2);
        QCOMPARE(f.gateway.lastArgs("splitWorklog").mid(0, 4), (QStringList{"w1", "task-a", startText, endText}));
    }

    void everyEditOfTheDraftClearsTheOldError_data() {
        QTest::addColumn<int>("edit");
        QTest::newRow("time") << 0;
        QTest::newRow("date") << 1;
        QTest::newRow("moving") << 2;
        QTest::newRow("moved half") << 3;
        QTest::newRow("destination query") << 4;
        QTest::newRow("destination selection") << 5;
    }

    void everyEditOfTheDraftClearsTheOldError() {
        QFETCH(int, edit);
        SplitFixture f;
        f.openWithDestinations();
        f.store.setMoving(true);
        f.store.split();
        f.gateway.respond("splitWorklog", BridgeReply::failure("The worklog overlaps another one", "worklog_overlap"));
        QCOMPARE(f.store.error(), QStringLiteral("The worklog overlaps another one"));
        QSignalSpy errorChanged(&f.store, &WorklogSplitStore::errorChanged);

        switch (edit) {
        case 0:
            f.store.setSplitTime("09:30");
            break;
        case 1:
            f.store.setSplitDate("2026-11-21");
            break;
        case 2:
            f.store.setMoving(false);
            break;
        case 3:
            f.store.setMovedHalf("earlier");
            break;
        case 4:
            f.store.destination()->setQuery("be");
            break;
        default:
            f.store.destination()->select(1);
            break;
        }

        QVERIFY(f.store.error().isEmpty());
        QCOMPARE(errorChanged.count(), 1);
    }

    void aSettingThatChangesNothingKeepsTheError() {
        SplitFixture f;
        f.openWithDestinations();
        f.store.split();
        f.gateway.respond("splitWorklog", BridgeReply::failure("The worklog overlaps another one", "worklog_overlap"));

        f.store.setSplitTime(f.store.splitTime());
        f.store.setMoving(true);
        f.store.setMovedHalf("later");
        f.store.setMovedHalf("sideways");

        QCOMPARE(f.store.error(), QStringLiteral("The worklog overlaps another one"));
    }

    void aRankingThatMovesTheChosenDestinationKeepsTheError() {
        SplitFixture f;
        f.openWithDestinations();
        f.store.destination()->select(1);
        f.store.split();
        // The user filters while the split runs, and the refusal arrives before the search answer.
        f.store.destination()->setQuery("g");
        f.gateway.respond("splitWorklog", BridgeReply::failure("The worklog overlaps another one", "worklog_overlap"));

        const QJsonObject gamma{{QStringLiteral("id"), QStringLiteral("task-c")},
                                {QStringLiteral("name"), QStringLiteral("Gamma")}};
        QVERIFY(f.gateway.respond("moveCandidates", BridgeReply::success(QJsonArray{gamma})));

        QCOMPARE(f.store.destination()->currentIndex(), 0);
        QCOMPARE(f.store.error(), QStringLiteral("The worklog overlaps another one"));
    }

    void anUncertainSplitSaysItCouldNotBeConfirmed() {
        SplitFixture f;
        QVERIFY(f.store.begin("w1"));
        QSignalSpy refresh(&f.store, &WorklogSplitStore::refreshRequested);

        f.store.split();
        f.gateway.respond("splitWorklog", writeUncertain());

        QVERIFY(f.store.error().contains(QStringLiteral("could not be confirmed")));
        QVERIFY(f.store.error().contains(QStringLiteral("Check the reloaded history")));
        QVERIFY(!f.store.error().contains(QStringLiteral("timed out")));
        QCOMPARE(refresh.count(), 1);
    }

    void cancellingDropsTheSearchAndSendsNothing() {
        SplitFixture f;
        QVERIFY(f.store.begin("w1"));

        f.store.cancel();
        f.gateway.respond("moveCandidates", betaAndGamma());
        f.store.split();

        QVERIFY(f.store.destination()->candidateRows().isEmpty());
        QVERIFY(!f.store.canSplit());
        QCOMPARE(f.gateway.count("splitWorklog"), 0);
    }

    void cancellingAnOpenSplitOnlyRefreshes() {
        SplitFixture f;
        QVERIFY(f.store.begin("w1"));
        QSignalSpy completed(&f.store, &WorklogSplitStore::splitCompleted);
        QSignalSpy refresh(&f.store, &WorklogSplitStore::refreshRequested);
        f.store.split();

        f.store.cancel();
        QVERIFY(!f.store.canSplit());
        f.gateway.respond("splitWorklog", splitSucceeded());

        QCOMPARE(completed.count(), 0);
        QCOMPARE(refresh.count(), 1);
    }

    void aNewDialogIgnoresTheAnswerOfAnOlderSplit() {
        SplitFixture f;
        QVERIFY(f.store.begin("w1"));
        f.store.split();
        QVERIFY(f.store.pending());

        QVERIFY(f.store.begin("w2"));

        QVERIFY(!f.store.pending());
        QSignalSpy completed(&f.store, &WorklogSplitStore::splitCompleted);
        QSignalSpy refresh(&f.store, &WorklogSplitStore::refreshRequested);
        f.gateway.respond("splitWorklog", BridgeReply::failure("Conflict"));
        QVERIFY(f.store.error().isEmpty());
        QCOMPARE(completed.count(), 0);
        QCOMPARE(refresh.count(), 1);
    }

    void aNewDialogStartsClean() {
        SplitFixture f;
        f.openWithDestinations();
        f.store.setSplitTime("09:30");
        f.store.setMoving(true);
        f.store.setMovedHalf("earlier");
        f.store.destination()->setQuery("g");
        f.gateway.respond("moveCandidates", betaAndGamma());
        f.store.split();
        f.gateway.respond("splitWorklog", BridgeReply::failure("Conflict"));
        QVERIFY(!f.store.error().isEmpty());

        QVERIFY(f.store.begin("w1"));

        QVERIFY(f.store.error().isEmpty());
        QCOMPARE(f.store.splitTime(), QStringLiteral("09:46"));
        QVERIFY(!f.store.moving());
        QCOMPARE(f.store.movedHalf(), QStringLiteral("later"));
        QVERIFY(f.store.destination()->query().isEmpty());
        QVERIFY(f.store.destination()->candidateRows().isEmpty());
        QVERIFY(f.store.canSplit());
    }

    void settingTheShownValuesEmitsNothing() {
        SplitFixture f;
        QVERIFY(f.store.begin("w1"));
        QSignalSpy fields(&f.store, &WorklogSplitStore::fieldsChanged);
        QSignalSpy moveChanged(&f.store, &WorklogSplitStore::moveChanged);

        f.store.setSplitDate("2026-11-20");
        f.store.setSplitTime("09:46");
        f.store.setMoving(false);
        f.store.setMovedHalf("later");
        QCOMPARE(fields.count(), 0);
        QCOMPARE(moveChanged.count(), 0);

        f.store.setSplitTime("09:47");
        QCOMPARE(fields.count(), 1);
    }

    void answersAfterTheStoreIsGoneAreDropped() {
        SplitFixture f;
        auto *store = new WorklogSplitStore(&f.gateway, &f.history, &f.clock);
        QVERIFY(store->begin("w1"));
        store->setMoving(true);
        f.gateway.respond("moveCandidates", betaAndGamma());
        store->split();
        store->destination()->setQuery("b");

        delete store;

        QVERIFY(f.gateway.respond("splitWorklog", splitSucceeded()));
        QVERIFY(f.gateway.respond("moveCandidates", betaAndGamma()));
    }
};

REGISTER_TEST(WorklogSplitTests)
#include "WorklogSplitTests.moc"
