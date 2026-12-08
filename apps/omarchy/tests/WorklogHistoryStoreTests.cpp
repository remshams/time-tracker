#include <QJsonArray>
#include <QScopeGuard>
#include <QSignalSpy>
#include <QTest>
#include <ctime>

#include "FakeTrackerGateway.h"
#include "ModelSpy.h"
#include "Features/TaskCatalog/TaskCatalogStore.h"
#include "Features/WorklogHistory/WorklogHistoryStore.h"
#include "TestRegistry.h"
#include "TestSupport.h"

using namespace TestSupport;

namespace {

TaskItem item(const QString &id, const QString &name) {
    TaskItem task;
    task.id = id;
    task.name = name;
    return task;
}

BridgeReply page(const QJsonArray &worklogs, const QString &next = QString(), bool reset = false) {
    return BridgeReply::success(historyJson(worklogs, next, reset));
}

QJsonObject log(const QString &id, const QString &start, const QString &end = QString()) {
    return worklogJson(id, "a", start, end);
}

// The clock shows 12:00 UTC, which is 13:00 local on 10 November.
struct Fixture {
    FakeTrackerGateway gateway;
    TestClock test{"2026-11-10T12:00:00.000Z"};
    TaskCatalogStore catalog{test.clock()};
    WorklogHistoryStore history{&gateway, &catalog, test.clock()};

    // Selects task "a", which asks for its history, and answers with `worklogs`.
    void load(const QJsonArray &worklogs, const QString &next = QString()) {
        catalog.accept({item("a", "Alpha"), item("b", "Beta")});
        gateway.respond("history", page(worklogs, next));
    }
};

} // namespace

class WorklogHistoryStoreTests : public QObject {
    Q_OBJECT
private slots:
    void reloadAfterClearReadsTheSelectedTask() {
        Fixture f;
        f.load({log(w1, "2026-11-10T08:00:00.000Z", "2026-11-10T09:00:00.000Z")});
        f.history.clear();
        QVERIFY(f.history.taskId().isEmpty());
        f.history.reload();
        QCOMPARE(f.history.taskId(), QStringLiteral("a"));
        QCOMPARE(f.gateway.lastArgs("history"), (QStringList{"a", QString()}));
    }

    void theRunningPartCarriesItsOffsetForTheLiveTimer() {
        Fixture f;
        // Started 23:00 local yesterday, so today's part begins one hour into the worklog.
        f.load({log(w1, "2026-11-09T22:00:00.000Z")});
        const auto today = f.history.days().first();
        QCOMPARE(today.runningOffset, 3600);
        QCOMPARE(today.runningSeconds, 13 * 3600);
        const auto &entry = today.entries.first();
        QCOMPARE(entry.runningOffset, 3600);
    }

    void theRunningRowRebuildsTheDaysOncePerMinute() {
        Fixture f;
        f.load({log(w1, "2026-11-10T11:00:00.000Z")});
        QSignalSpy days(&f.history, &WorklogHistoryStore::daysChanged);
        f.test.advanceTo("2026-11-10T12:00:01.000Z");
        f.test.advanceTo("2026-11-10T12:00:30.000Z");
        QCOMPARE(days.count(), 1);
        f.test.advanceTo("2026-11-10T12:01:00.000Z");
        QCOMPARE(days.count(), 2);
    }

    void rowsOfAWorklogPastMidnightHaveTheirOwnKeys() {
        Fixture f;
        f.load({log(w1, "2026-11-09T22:00:00.000Z")});
        const QList<TimelineDay> days = f.history.days();
        const auto &today = days.at(0);
        const auto &todayRow = today.entries.first();
        const auto &yesterdayRow = days.at(1).entries.first();
        QCOMPARE(todayRow.rowKey, w1 + QStringLiteral("@2026-11-10"));
        QCOMPARE(yesterdayRow.rowKey, w1 + QStringLiteral("@2026-11-09"));
        // Both rows belong to a running worklog, so neither offers Delete.
        QVERIFY(todayRow.worklogRunning);
        QVERIFY(yesterdayRow.worklogRunning);
        QCOMPARE(today.runningWorklogId, w1);
        QVERIFY(days.at(1).runningWorklogId.isEmpty());
    }

    void reloadWithoutASelectionDoesNothing() {
        Fixture f;
        f.history.reload();
        QVERIFY(f.gateway.calls.isEmpty());
    }

    void startsEmpty() {
        Fixture f;
        QVERIFY(f.history.taskId().isEmpty());
        QVERIFY(!f.history.loading());
        QVERIFY(!f.history.loaded());
        QVERIFY(!f.history.hasMore());
        QCOMPARE(f.history.count(), 0);
        QVERIFY(f.history.days().isEmpty());
        QVERIFY(f.history.error().isEmpty());
        QVERIFY(f.history.worklogs().isEmpty());
    }

    // Loading

    void selectingATaskLoadsItsFirstPage() {
        Fixture f;
        QSignalSpy loading(&f.history, &WorklogHistoryStore::loadingChanged);
        f.catalog.accept({item("a", "Alpha"), item("b", "Beta")});
        QCOMPARE(f.history.taskId(), QStringLiteral("a"));
        QCOMPARE(f.gateway.count("history"), 1);
        QCOMPARE(f.gateway.lastArgs("history"), QStringList({"a", ""}));
        QVERIFY(f.history.loading());
        QVERIFY(!f.history.loaded());
        QCOMPARE(loading.count(), 1);
        f.gateway.respond("history", page({log(w1, "2026-11-10T09:00:00.000Z", "2026-11-10T10:00:00.000Z")}));
        QVERIFY(!f.history.loading());
        QVERIFY(f.history.loaded());
        QCOMPARE(f.history.count(), 1);
        QVERIFY(!f.history.hasMore());
        QCOMPARE(loading.count(), 2);
    }

    void changingTheSelectionLoadsTheNewTaskAndDropsTheOldRows() {
        Fixture f;
        f.load({log(w1, "2026-11-10T09:00:00.000Z", "2026-11-10T10:00:00.000Z")});
        f.catalog.select("b");
        QCOMPARE(f.history.taskId(), QStringLiteral("b"));
        QCOMPARE(f.history.count(), 0);
        QVERIFY(!f.history.loaded());
        QCOMPARE(f.gateway.lastArgs("history"), QStringList({"b", ""}));
    }

    void selectingTheSameTaskAgainDoesNotReload() {
        Fixture f;
        f.load({});
        f.catalog.accept({item("a", "Alpha renamed"), item("b", "Beta")});
        QCOMPARE(f.gateway.count("history"), 1);
    }

    void anEmptyCatalogClearsTheHistory() {
        Fixture f;
        f.load({log(w1, "2026-11-10T09:00:00.000Z", "2026-11-10T10:00:00.000Z")});
        f.catalog.accept({});
        QVERIFY(f.history.taskId().isEmpty());
        QCOMPARE(f.history.count(), 0);
        QCOMPARE(f.gateway.count("history"), 1);
    }

    void anAnswerForAnEarlierTaskIsDropped() {
        Fixture f;
        f.catalog.accept({item("a", "Alpha"), item("b", "Beta")});
        f.catalog.select("b");
        // The answer for "a" arrives after the user moved on.
        f.gateway.respond("history", page({log(w1, "2026-11-10T09:00:00.000Z", "2026-11-10T10:00:00.000Z")}));
        QCOMPARE(f.history.count(), 0);
        QVERIFY(f.history.loading());
        f.gateway.respond("history",
                          page({worklogJson(w9, "b", "2026-11-10T08:00:00.000Z", "2026-11-10T08:30:00.000Z")}));
        QCOMPARE(f.history.count(), 1);
        QCOMPARE(f.history.worklogs().first().id, w9);
        QVERIFY(!f.history.loading());
    }

    void aFailureForAnEarlierTaskIsDropped() {
        Fixture f;
        f.catalog.accept({item("a", "Alpha"), item("b", "Beta")});
        f.catalog.select("b");
        f.gateway.respond("history", BridgeReply::failure("old failure"));
        QVERIFY(f.history.error().isEmpty());
    }

    void anAnswerAfterTheStoreIsGoneIsIgnored() {
        FakeTrackerGateway gateway;
        TestClock test;
        TaskCatalogStore catalog(test.clock());
        auto *history = new WorklogHistoryStore(&gateway, &catalog, test.clock());
        catalog.accept({item("a", "Alpha")});
        delete history;
        QVERIFY(gateway.respond("history", page({})));
    }

    // Reloading

    void reloadKeepsTheShownRowsUntilTheNewPageArrives() {
        Fixture f;
        f.load({log(w1, "2026-11-10T09:00:00.000Z", "2026-11-10T10:00:00.000Z")});
        f.history.reload();
        QVERIFY(f.history.loading());
        QCOMPARE(f.history.count(), 1);
        QCOMPARE(f.gateway.lastArgs("history"), QStringList({"a", ""}));
        f.gateway.respond("history", page({log(w2, "2026-11-10T09:30:00.000Z", "2026-11-10T10:00:00.000Z"),
                                           log(w1, "2026-11-10T09:00:00.000Z", "2026-11-10T09:30:00.000Z")}));
        QCOMPARE(f.history.count(), 2);
        QCOMPARE(f.history.worklogs().first().id, w2);
    }

    void reloadWithoutATaskDoesNothing() {
        Fixture f;
        f.history.reload();
        QVERIFY(f.gateway.calls.isEmpty());
    }

    // Paging

    void loadMoreAsksForTheNextPageAndAppends() {
        Fixture f;
        f.load({log(w3, "2026-11-10T09:00:00.000Z", "2026-11-10T10:00:00.000Z")}, "cursor-1");
        QVERIFY(f.history.hasMore());
        f.history.loadMore();
        QCOMPARE(f.gateway.lastArgs("history"), QStringList({"a", "cursor-1"}));
        QVERIFY(f.history.loading());
        f.gateway.respond("history",
                          page({log(w2, "2026-11-09T09:00:00.000Z", "2026-11-09T10:00:00.000Z")}, "cursor-2"));
        QCOMPARE(f.history.count(), 2);
        QCOMPARE(f.history.worklogs().last().id, w2);
        QVERIFY(f.history.hasMore());
        f.history.loadMore();
        QCOMPARE(f.gateway.lastArgs("history"), QStringList({"a", "cursor-2"}));
        f.gateway.respond("history", page({log(w1, "2026-11-08T09:00:00.000Z", "2026-11-08T10:00:00.000Z")}));
        QCOMPARE(f.history.count(), 3);
        QVERIFY(!f.history.hasMore());
    }

    void loadMoreWithoutAnotherPageDoesNothing() {
        Fixture f;
        f.load({});
        f.history.loadMore();
        QCOMPARE(f.gateway.count("history"), 1);
    }

    void loadMoreWhileLoadingDoesNothing() {
        Fixture f;
        f.load({}, "cursor-1");
        f.history.loadMore();
        f.history.loadMore();
        QCOMPARE(f.gateway.count("history"), 2);
    }

    void aResetPageReplacesTheRowsEvenForALaterPage() {
        Fixture f;
        f.load({log(w3, "2026-11-10T09:00:00.000Z", "2026-11-10T10:00:00.000Z")}, "cursor-1");
        f.history.loadMore();
        f.gateway.respond("history",
                          page({log(w9, "2026-11-10T11:00:00.000Z", "2026-11-10T11:30:00.000Z")}, QString(), true));
        QCOMPARE(f.history.count(), 1);
        QCOMPARE(f.history.worklogs().first().id, w9);
        QVERIFY(!f.history.hasMore());
    }

    void aPageWithoutResetAppendsToTheRows() {
        Fixture f;
        f.load({log(w3, "2026-11-10T09:00:00.000Z", "2026-11-10T10:00:00.000Z")}, "cursor-1");
        f.history.loadMore();
        f.gateway.respond("history",
                          page({log(w2, "2026-11-09T09:00:00.000Z", "2026-11-09T10:00:00.000Z")}, QString(), false));
        QCOMPARE(f.history.count(), 2);
    }

    void rowsAnnounceThemselvesWhenAPageArrives() {
        Fixture f;
        f.catalog.accept({item("a", "Alpha")});
        QSignalSpy rows(&f.history, &WorklogHistoryStore::rowsChanged);
        QSignalSpy days(&f.history, &WorklogHistoryStore::daysChanged);
        f.gateway.respond("history", page({log(w1, "2026-11-10T09:00:00.000Z", "2026-11-10T10:00:00.000Z")}));
        QCOMPARE(rows.count(), 1);
        QCOMPARE(days.count(), 1);
    }

    // Errors

    void aFailedLoadShowsTheErrorAndKeepsTheRows() {
        Fixture f;
        f.load({log(w1, "2026-11-10T09:00:00.000Z", "2026-11-10T10:00:00.000Z")});
        QSignalSpy error(&f.history, &WorklogHistoryStore::errorChanged);
        f.history.reload();
        f.gateway.respond("history", BridgeReply::failure("Server unreachable"));
        QCOMPARE(f.history.error(), QStringLiteral("Server unreachable"));
        QCOMPARE(error.count(), 1);
        QVERIFY(!f.history.loading());
        QCOMPARE(f.history.count(), 1);
        QVERIFY(f.history.loaded());
    }

    void anUnreadablePageShowsAGenericError() {
        Fixture f;
        f.catalog.accept({item("a", "Alpha")});
        f.gateway.respond("history", BridgeReply::success(QJsonValue::Null));
        QCOMPARE(f.history.error(), QStringLiteral("The history could not be read"));
        QVERIFY(!f.history.loaded());
    }

    void aSuccessfulLoadClearsTheError() {
        Fixture f;
        f.catalog.accept({item("a", "Alpha")});
        f.gateway.respond("history", BridgeReply::failure("Server unreachable"));
        QSignalSpy error(&f.history, &WorklogHistoryStore::errorChanged);
        f.history.reload();
        f.gateway.respond("history", page({}));
        QVERIFY(f.history.error().isEmpty());
        QCOMPARE(error.count(), 1);
        QVERIFY(f.history.loaded());
    }

    // Clearing

    void clearDropsRowsAndStaleAnswers() {
        Fixture f;
        f.catalog.accept({item("a", "Alpha")});
        QSignalSpy rows(&f.history, &WorklogHistoryStore::rowsChanged);
        QSignalSpy days(&f.history, &WorklogHistoryStore::daysChanged);
        f.history.clear();
        QVERIFY(f.history.taskId().isEmpty());
        QVERIFY(!f.history.loading());
        QVERIFY(!f.history.loaded());
        QCOMPARE(rows.count(), 1);
        QCOMPARE(days.count(), 1);
        // The answer of the request that was in flight no longer applies.
        f.gateway.respond("history", page({log(w1, "2026-11-10T09:00:00.000Z", "2026-11-10T10:00:00.000Z")}));
        QCOMPARE(f.history.count(), 0);
        QVERIFY(!f.history.loaded());
    }

    void clearRemovesTheError() {
        Fixture f;
        f.catalog.accept({item("a", "Alpha")});
        f.gateway.respond("history", BridgeReply::failure("Server unreachable"));
        f.history.clear();
        QVERIFY(f.history.error().isEmpty());
    }

    // Days

    void groupsWorklogsByLocalDay() {
        Fixture f;
        f.load({log(w1, "2026-11-10T11:00:00.000Z"), log(w2, "2026-11-10T08:00:00.000Z", "2026-11-10T09:30:00.000Z"),
                log(w3, "2026-11-09T09:00:00.000Z", "2026-11-09T10:00:00.000Z"),
                log(w4, "2026-11-03T09:00:00.000Z", "2026-11-03T09:10:00.000Z")});
        const QList<TimelineDay> days = f.history.days();
        QCOMPARE(days.size(), 3);
        const auto &today = days.at(0);
        QCOMPARE(today.label, QStringLiteral("Today"));
        QCOMPARE(today.date, QDate(2026, 11, 10));
        // The running worklog counts up to now: one hour. Then 90 minutes.
        QCOMPARE(today.totalSeconds, 3600 + 5400);
        QCOMPARE(today.entries.size(), 2);
        const auto &yesterday = days.at(1);
        QCOMPARE(yesterday.label, QStringLiteral("Yesterday"));
        QCOMPARE(yesterday.totalSeconds, 3600);
        QCOMPARE(yesterday.entries.size(), 1);
        const auto &older = days.at(2);
        QCOMPARE(older.totalSeconds, 600);
        QVERIFY(older.label != QStringLiteral("Today"));
    }

    void aDayHoldsEntriesOnlyFromItsOwnDate() {
        Fixture f;
        f.load({log(w1, "2026-11-10T08:00:00.000Z", "2026-11-10T09:00:00.000Z"),
                log(w2, "2026-11-09T08:00:00.000Z", "2026-11-09T09:00:00.000Z")});
        const QList<TimelineDay> days = f.history.days();
        QCOMPARE(days.at(0).entries.first().worklogId, w1);
        QCOMPARE(days.at(1).entries.first().worklogId, w2);
        QCOMPARE(days.at(1).entries.size(), 1);
    }

    void entriesCarryLabelsDurationAndAxisPosition() {
        Fixture f;
        f.load({log(w1, "2026-11-10T11:00:00.000Z"), log(w2, "2026-11-10T08:00:00.000Z", "2026-11-10T09:30:00.000Z")});
        // Local hours 9 to 13 widen to eight hours, two on each side.
        QCOMPARE(f.history.axisStartHour(), 7);
        QCOMPARE(f.history.axisEndHour(), 15);
        const auto entries = f.history.days().first().entries;
        const auto &running = entries.at(0);
        QCOMPARE(running.worklogId, w1);
        QVERIFY(running.running);
        QCOMPARE(running.startLabel, QStringLiteral("12:00"));
        QCOMPARE(running.endLabel, QStringLiteral("now"));
        QCOMPARE(running.seconds, 3600);
        QCOMPARE(running.from, 0.625);
        QCOMPARE(running.to, 0.75);
        const auto &closed = entries.at(1);
        QVERIFY(!closed.running);
        QCOMPARE(closed.startLabel, QStringLiteral("09:00"));
        QCOMPARE(closed.endLabel, QStringLiteral("10:30"));
        QCOMPARE(closed.seconds, 5400);
        QCOMPARE(closed.from, 0.25);
        QCOMPARE(closed.to, 0.4375);
    }

    void aWorklogPastMidnightShowsOnBothDays() {
        Fixture f;
        // 22:00 to 01:00 local: one hour on the 10th, two hours on the 9th.
        f.load({log(w1, "2026-11-09T21:00:00.000Z", "2026-11-10T00:00:00.000Z")});
        const QList<TimelineDay> days = f.history.days();
        QCOMPARE(days.size(), 2);
        const auto &later = days.at(0);
        QCOMPARE(later.totalSeconds, 3600);
        const auto &morning = later.entries.first();
        QCOMPARE(morning.worklogId, w1);
        QCOMPARE(morning.startLabel, QStringLiteral("00:00"));
        QCOMPARE(morning.endLabel, QStringLiteral("01:00"));
        QCOMPARE(morning.seconds, 3600);
        QCOMPARE(morning.from, 0.0);
        const auto &earlier = days.at(1);
        QCOMPARE(earlier.totalSeconds, 2 * 3600);
        const auto &evening = earlier.entries.first();
        QCOMPARE(evening.startLabel, QStringLiteral("22:00"));
        QCOMPARE(evening.endLabel, QStringLiteral("24:00"));
        QCOMPARE(evening.to, 1.0);
        // The axis covers both parts: midnight to the end of the day.
        QCOMPARE(f.history.axisStartHour(), 0);
        QCOMPARE(f.history.axisEndHour(), 24);
    }

    void aRunningWorklogFromYesterdayIsRunningOnlyOnToday() {
        Fixture f;
        // The clock is 13:00 local on the 10th; the worklog started at 23:00 local on the 9th.
        f.load({log(w1, "2026-11-09T22:00:00.000Z")});
        const QList<TimelineDay> days = f.history.days();
        QCOMPARE(days.size(), 2);
        const auto &today = days.at(0).entries.first();
        QVERIFY(today.running);
        QCOMPARE(today.endLabel, QStringLiteral("now"));
        const auto &yesterday = days.at(1).entries.first();
        QVERIFY(!yesterday.running);
        QVERIFY(yesterday.worklogRunning);
        QCOMPARE(yesterday.endLabel, QStringLiteral("24:00"));
    }

    void theOldestDayHidesItsTotalWhileOlderWorklogsAreUnloaded() {
        Fixture f;
        f.load({log(w1, "2026-11-10T08:00:00.000Z", "2026-11-10T09:00:00.000Z"),
                log(w2, "2026-11-09T08:00:00.000Z", "2026-11-09T09:00:00.000Z")},
               "cursor-2");
        const QList<TimelineDay> days = f.history.days();
        QCOMPARE(days.at(0).totalSeconds, std::optional<qint64>(3600));
        QVERIFY(!days.at(1).totalSeconds);
        WorklogTimelineModel *model = f.history.timeline();
        QVERIFY(!model->data(model->index(2), WorklogTimelineModel::TotalSecondsRole).isValid());
    }

    void aGroupingTheCoreRefusesShowsItsMessage() {
        Fixture f;
        // The core reads worklog IDs as UUIDs.
        f.load({log("w-short", "2026-11-10T08:00:00.000Z", "2026-11-10T09:00:00.000Z")});
        QCOMPARE(f.history.error(), QStringLiteral("Invalid worklog ID"));
        QCOMPARE(f.history.count(), 1);
        QVERIFY(f.history.days().isEmpty());
        QCOMPARE(f.history.axisStartHour(), 9);
        QCOMPARE(f.history.axisEndHour(), 17);
    }

    void aZoneWithoutAnIanaNameGroupsWithItsCurrentOffset() {
        const QByteArray zone = qgetenv("TZ");
        const auto restore = qScopeGuard([&] {
            qputenv("TZ", zone);
            tzset();
        });
        // A POSIX zone rule three hours east of UTC.
        qputenv("TZ", "XYZ-3");
        tzset();
        Fixture f;
        f.load({log(w1, "2026-11-10T08:00:00.000Z", "2026-11-10T09:00:00.000Z")});
        QVERIFY(f.history.error().isEmpty());
        QCOMPARE(f.history.days().first().entries.first().startLabel, QStringLiteral("11:00"));
    }

    void aWorklogThatEndsBeforeItStartsHasNoLengthAndStaysOnTheAxis() {
        Fixture f;
        f.load({log(w1, "2026-11-10T09:00:00.000Z", "2026-11-09T09:00:00.000Z")});
        // A moment at 10:00 local, in the middle of the axis from 6 to 14.
        const auto entry = f.history.days().first().entries.first();
        QCOMPARE(entry.seconds, 0);
        QCOMPARE(entry.from, 0.5);
        QCOMPARE(entry.to, 0.5);
    }

    void emptyHistoryUsesTheDefaultAxis() {
        Fixture f;
        f.load({});
        QCOMPARE(f.history.axisStartHour(), 9);
        QCOMPARE(f.history.axisEndHour(), 17);
        QVERIFY(f.history.days().isEmpty());
    }

    void theAxisSpansAtLeastEightHours() {
        Fixture f;
        f.load({log(w1, "2026-11-10T08:00:00.000Z", "2026-11-10T08:30:00.000Z")});
        // 09:00 to 09:30 local fills the hours 9 to 10. The axis widens to eight hours, the
        // start by the larger half.
        QCOMPARE(f.history.axisStartHour(), 5);
        QCOMPARE(f.history.axisEndHour(), 13);
        const auto entry = f.history.days().first().entries.first();
        QCOMPARE(entry.from, 0.5);
        QCOMPARE(entry.to, 0.5625);
    }

    void theAxisGrowsToTheLatestEnd() {
        Fixture f;
        f.load({log(w1, "2026-11-10T08:00:00.000Z", "2026-11-10T08:30:00.000Z"),
                log(w2, "2026-11-10T14:00:00.000Z", "2026-11-10T16:10:00.000Z")});
        // The latest end is 17:10 local, so the axis ends at 18.
        QCOMPARE(f.history.axisEndHour(), 18);
    }

    void theAxisWidensToEarlierHoursNearMidnight() {
        Fixture f;
        // 21:00 to 23:30 local: the axis can't pass midnight, so it starts earlier.
        f.load({log(w1, "2026-11-10T20:00:00.000Z", "2026-11-10T22:30:00.000Z")});
        QCOMPARE(f.history.axisStartHour(), 16);
        QCOMPARE(f.history.axisEndHour(), 24);
    }

    void aNewDayRelabelsTheDays() {
        Fixture f;
        f.load({log(w1, "2026-11-10T08:00:00.000Z", "2026-11-10T09:00:00.000Z")});
        QSignalSpy days(&f.history, &WorklogHistoryStore::daysChanged);
        f.test.advanceTo("2026-11-11T08:00:00.000Z");
        QCOMPARE(days.count(), 1);
        QCOMPARE(f.history.days().first().label, QStringLiteral("Yesterday"));
    }

    void ticksAnnounceDaysOnlyWhileTheNewestWorklogRuns() {
        Fixture f;
        f.load({log(w1, "2026-11-10T08:00:00.000Z", "2026-11-10T09:00:00.000Z")});
        QSignalSpy days(&f.history, &WorklogHistoryStore::daysChanged);
        f.test.clock()->tick();
        QCOMPARE(days.count(), 0);
        f.history.clear();
        days.clear();
        f.test.clock()->tick();
        QCOMPARE(days.count(), 0);
        f.catalog.select("b");
        f.catalog.select("a");
        f.gateway.respond("history", page({}));
        f.gateway.respond("history", page({log(w2, "2026-11-10T11:00:00.000Z")}));
        days.clear();
        f.test.clock()->tick();
        QCOMPARE(days.count(), 1);
    }

    // The timeline model

    void theTimelineListsEachDayHeaderBeforeItsEntries() {
        Fixture f;
        f.load({log(w1, "2026-11-10T11:00:00.000Z"), log(w2, "2026-11-10T08:00:00.000Z", "2026-11-10T09:30:00.000Z"),
                log(w3, "2026-11-09T09:00:00.000Z", "2026-11-09T10:00:00.000Z")});
        WorklogTimelineModel *model = f.history.timeline();
        QStringList keys;
        for (int row = 0; row < model->rowCount(); ++row) {
            keys.append(model->data(model->index(row), WorklogTimelineModel::RowKeyRole).toString());
        }
        QCOMPARE(keys,
                 (QStringList{"2026-11-10", w1 + "@2026-11-10", w2 + "@2026-11-10", "2026-11-09", w3 + "@2026-11-09"}));
        QCOMPARE(model->entryKeys(), (QStringList{w1 + "@2026-11-10", w2 + "@2026-11-10", w3 + "@2026-11-09"}));
    }

    void theTimelineRowsExposeTheirRoles() {
        Fixture f;
        // Started 23:00 local yesterday, so today's part begins one hour into the worklog.
        f.load({log(w1, "2026-11-09T22:00:00.000Z")});
        WorklogTimelineModel *model = f.history.timeline();
        const QModelIndex header = model->index(0);
        QCOMPARE(model->data(header, WorklogTimelineModel::KindRole).toString(), QStringLiteral("day"));
        QCOMPARE(model->data(header, WorklogTimelineModel::LabelRole).toString(), QStringLiteral("Today"));
        QCOMPARE(model->data(header, WorklogTimelineModel::TotalSecondsRole).toLongLong(), 13 * 3600);
        QCOMPARE(model->data(header, WorklogTimelineModel::RunningWorklogIdRole).toString(), w1);
        QCOMPARE(model->data(header, WorklogTimelineModel::RunningSecondsRole).toLongLong(), 13 * 3600);
        QCOMPARE(model->data(header, WorklogTimelineModel::RunningOffsetRole).toLongLong(), 3600);
        QVERIFY(!model->data(header, WorklogTimelineModel::WorklogIdRole).isValid());
        const QModelIndex entry = model->index(1);
        QCOMPARE(model->data(entry, WorklogTimelineModel::KindRole).toString(), QStringLiteral("entry"));
        QCOMPARE(model->data(entry, WorklogTimelineModel::RowKeyRole).toString(), w1 + QStringLiteral("@2026-11-10"));
        QCOMPARE(model->data(entry, WorklogTimelineModel::WorklogIdRole).toString(), w1);
        QVERIFY(model->data(entry, WorklogTimelineModel::RunningRole).toBool());
        QVERIFY(model->data(entry, WorklogTimelineModel::WorklogRunningRole).toBool());
        QCOMPARE(model->data(entry, WorklogTimelineModel::StartLabelRole).toString(), QStringLiteral("00:00"));
        QCOMPARE(model->data(entry, WorklogTimelineModel::EndLabelRole).toString(), QStringLiteral("now"));
        QCOMPARE(model->data(entry, WorklogTimelineModel::SecondsRole).toLongLong(), 13 * 3600);
        QCOMPARE(model->data(entry, WorklogTimelineModel::RunningOffsetRole).toLongLong(), 3600);
        QCOMPARE(model->data(entry, WorklogTimelineModel::FromRole).toDouble(), 0.0);
        QCOMPARE(model->data(entry, WorklogTimelineModel::ToRole).toDouble(), 13.0 / 24.0);
        QVERIFY(!model->data(entry, WorklogTimelineModel::LabelRole).isValid());
        const QHash<int, QByteArray> names = model->roleNames();
        QCOMPARE(names.size(), 15);
        for (const char *name :
             {"kind", "rowKey", "label", "totalSeconds", "runningWorklogId", "runningSeconds", "runningOffset",
              "worklogId", "running", "worklogRunning", "startLabel", "endLabel", "seconds", "from", "to"}) {
            QVERIFY2(names.values().contains(QByteArray(name)), name);
        }
    }

    void aReloadWithTheSameWorklogsLeavesTheTimelineAlone() {
        Fixture f;
        f.load({log(w1, "2026-11-10T08:00:00.000Z", "2026-11-10T09:00:00.000Z"),
                log(w2, "2026-11-09T08:00:00.000Z", "2026-11-09T09:00:00.000Z")});
        ModelSpy spy(f.history.timeline());
        QSignalSpy keys(f.history.timeline(), &WorklogTimelineModel::entryKeysChanged);
        f.history.reload();
        f.gateway.respond("history", page({log(w1, "2026-11-10T08:00:00.000Z", "2026-11-10T09:00:00.000Z"),
                                           log(w2, "2026-11-09T08:00:00.000Z", "2026-11-09T09:00:00.000Z")}));
        QVERIFY(spy.rowsKept());
        QVERIFY(spy.changed.isEmpty());
        QCOMPARE(keys.count(), 0);
    }

    void aMinuteOfRunningChangesOnlyTheRunningRowAndItsDay() {
        Fixture f;
        // Rows: today's header, the running w1, the closed w2. The axis stays at 09 to 17.
        f.load({log(w1, "2026-11-10T11:00:00.000Z"), log(w2, "2026-11-10T08:00:00.000Z", "2026-11-10T09:30:00.000Z")});
        ModelSpy spy(f.history.timeline());
        f.test.advanceTo("2026-11-10T12:01:00.000Z");
        QVERIFY(spy.rowsKept());
        QCOMPARE(spy.changedRows(), (QList<int>{0, 1}));
        QCOMPARE(spy.changedRoles(0),
                 (QList<int>{WorklogTimelineModel::TotalSecondsRole, WorklogTimelineModel::RunningSecondsRole}));
        QCOMPARE(spy.changedRoles(1), (QList<int>{WorklogTimelineModel::SecondsRole, WorklogTimelineModel::ToRole}));
    }

    void anOlderPageAppendsRows() {
        Fixture f;
        f.load({log(w1, "2026-11-10T08:00:00.000Z", "2026-11-10T09:00:00.000Z")}, "cursor-2");
        ModelSpy spy(f.history.timeline());
        QSignalSpy keys(f.history.timeline(), &WorklogTimelineModel::entryKeysChanged);
        f.history.loadMore();
        f.gateway.respond("history", page({log(w2, "2026-11-09T08:00:00.000Z", "2026-11-09T09:00:00.000Z")}));
        QVERIFY(spy.reset.isEmpty());
        QVERIFY(spy.removed.isEmpty());
        QVERIFY(spy.moved.isEmpty());
        // The day header and its entry.
        QCOMPARE(spy.inserted.count(), 2);
        // The first day was the oldest loaded one, so its total shows only now.
        QCOMPARE(spy.changedRows(), (QList<int>{0}));
        QCOMPARE(spy.changedRoles(0), (QList<int>{WorklogTimelineModel::TotalSecondsRole}));
        QCOMPARE(keys.count(), 1);
        QCOMPARE(f.history.timeline()->entryKeys(), (QStringList{w1 + "@2026-11-10", w2 + "@2026-11-09"}));
    }

    void clearingEmptiesTheTimeline() {
        Fixture f;
        f.load({log(w1, "2026-11-10T08:00:00.000Z", "2026-11-10T09:00:00.000Z")});
        f.history.clear();
        QCOMPARE(f.history.timeline()->rowCount(), 0);
        QVERIFY(f.history.timeline()->entryKeys().isEmpty());
    }

    // Single worklogs

    void worklogLooksUpById() {
        Fixture f;
        f.load({log(w1, "2026-11-10T11:00:00.000000Z"),
                log(w2, "2026-11-10T08:00:00.000000Z", "2026-11-10T09:30:00.000000Z")});
        const std::optional<WorklogItem> closed = f.history.worklog(w2);
        QVERIFY(closed);
        QCOMPARE(closed->endText, QStringLiteral("2026-11-10T09:30:00.000000Z"));
        QVERIFY(!f.history.worklog("missing"));
    }
};

REGISTER_TEST(WorklogHistoryStoreTests)
#include "WorklogHistoryStoreTests.moc"
