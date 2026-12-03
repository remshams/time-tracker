#include <QDirIterator>
#include <QElapsedTimer>
#include <QJsonArray>
#include <QJsonObject>
#include <QTemporaryDir>
#include <QTest>
#include <QThread>
#include <memory>
#include <optional>

#include "Bridge/RustTrackerGateway.h"
#include "Contracts/Models.h"
#include "TestRegistry.h"

namespace {

using Done = TrackerGateway::Callback;

// Runs one gateway call and waits for its answer on the event loop.
BridgeReply await(const std::function<void(Done)> &call) {
    std::optional<BridgeReply> reply;
    call([&reply](const BridgeReply &answer) { reply = answer; });
    QElapsedTimer timer;
    timer.start();
    while (!reply && timer.elapsed() < 15000) {
        QTest::qWait(2);
    }
    return reply.value_or(BridgeReply::failure(QStringLiteral("No answer within 15 seconds")));
}

QString dataString(const BridgeReply &reply, const QString &object, const QString &key) {
    return reply.data.toObject().value(object).toObject().value(key).toString();
}

// The wall clock is fine here: the real bridge only needs times in a sensible order.
QDateTime ago(int seconds) {
    return QDateTime::currentDateTimeUtc().addSecs(-seconds);
}

} // namespace

// Runs against the real Rust bridge with a database in a temporary directory.
class RustTrackerGatewayTests : public QObject {
    Q_OBJECT
private:
    QTemporaryDir dataHome_;
    QTemporaryDir configHome_;

    BridgeReply overview(RustTrackerGateway &gateway) {
        return await([&](const Done &done) { gateway.refreshOverview(ago(86400), ago(-86400), ago(0), done); });
    }

    QString createTask(RustTrackerGateway &gateway, const QString &name) {
        const BridgeReply reply = await([&](const Done &done) { gateway.createTask(name, ago(7200), done); });
        return dataString(reply, "task", "id");
    }

    std::optional<TaskItem> findTask(RustTrackerGateway &gateway, const QString &id) {
        const Overview current = Overview::fromJson(overview(gateway).data);
        for (const TaskItem &task : current.tasks.value_or(QList<TaskItem>())) {
            if (task.id == id) {
                return task;
            }
        }
        return std::nullopt;
    }

private slots:
    void initTestCase() {
        QVERIFY(dataHome_.isValid());
        QVERIFY(configHome_.isValid());
        // The local database lives under XDG_DATA_HOME; nothing may reach the user's data.
        qputenv("XDG_DATA_HOME", dataHome_.path().toUtf8());
        qputenv("XDG_CONFIG_HOME", configHome_.path().toUtf8());
    }

    void everyCallFailsBeforeAConnectionIsOpen() {
        RustTrackerGateway gateway;
        const BridgeReply reply = overview(gateway);
        QVERIFY(!reply.ok);
        QCOMPARE(reply.error, QStringLiteral("Database is not open"));
        QVERIFY(!await([&](const Done &done) { gateway.history("task", QString(), done); }).ok);
        QVERIFY(!await([&](const Done &done) { gateway.createTask("Name", ago(0), done); }).ok);
        const BridgeReply split = await([&](const Done &done) {
            gateway.splitWorklog("worklog", "task", "start", QString(), ago(0), QString(), QString(), ago(0), done);
        });
        QCOMPARE(split.error, QStringLiteral("Database is not open"));
    }

    void quittingStillRunsQueuedWritesAndSkipsQueuedReads() {
        int readAnswers = 0;
        {
            RustTrackerGateway gateway;
            QVERIFY(await([&](const Done &done) { gateway.connectTo({false, QString()}, done); }).ok);
            // Queued behind each other; the gateway goes away before any of them runs.
            gateway.refreshOverview(ago(86400), ago(-86400), ago(0), [&](const BridgeReply &) { ++readAnswers; });
            gateway.createTask(QStringLiteral("Written while quitting"), ago(60), [](const BridgeReply &) {});
            gateway.history(QStringLiteral("task"), QString(), [&](const BridgeReply &) { ++readAnswers; });
        }
        QCOMPARE(readAnswers, 0);
        RustTrackerGateway reopened;
        QVERIFY(await([&](const Done &done) { reopened.connectTo({false, QString()}, done); }).ok);
        const Overview current = Overview::fromJson(overview(reopened).data);
        bool written = false;
        for (const TaskItem &task : current.tasks.value_or(QList<TaskItem>())) {
            written = written || task.name == QStringLiteral("Written while quitting");
        }
        QVERIFY(written);
    }

    void connectingTheLocalDatabaseCreatesItInTheDataHome() {
        RustTrackerGateway gateway;
        const BridgeReply reply = await([&](const Done &done) { gateway.connectTo({false, QString()}, done); });
        QVERIFY2(reply.ok, qPrintable(reply.error));
        QVERIFY(reply.data.toObject().value("compatible").toBool());
        QDirIterator files(dataHome_.path(), {"tt.db"}, QDir::Files, QDirIterator::Subdirectories);
        QVERIFY(files.hasNext());
    }

    void testingTheLocalDatabaseLeavesTheConnectionAlone() {
        RustTrackerGateway gateway;
        QVERIFY(await([&](const Done &done) { gateway.connectTo({false, QString()}, done); }).ok);
        const QString id = createTask(gateway, "Kept by the test");
        QVERIFY(await([&](const Done &done) { gateway.testConnection({false, QString()}, done); }).ok);
        QVERIFY(findTask(gateway, id));
    }

    void answersArriveOnTheGuiThread() {
        RustTrackerGateway gateway;
        QThread *answeredOn = nullptr;
        const BridgeReply reply = await([&](const Done &done) {
            gateway.connectTo({false, QString()}, [&answeredOn, done](const BridgeReply &answer) {
                answeredOn = QThread::currentThread();
                done(answer);
            });
        });
        QVERIFY(reply.ok);
        QCOMPARE(answeredOn, QThread::currentThread());
    }

    void callsRunInTheOrderTheyWereIssued() {
        RustTrackerGateway gateway;
        QVERIFY(await([&](const Done &done) { gateway.connectTo({false, QString()}, done); }).ok);
        std::optional<BridgeReply> created;
        std::optional<BridgeReply> read;
        gateway.createTask("Created in order", ago(600), [&](const BridgeReply &reply) { created = reply; });
        gateway.refreshOverview(ago(86400), ago(-86400), ago(0), [&](const BridgeReply &reply) { read = reply; });
        QTRY_VERIFY_WITH_TIMEOUT(created && read, 15000);
        QVERIFY(created->ok);
        const QString id = dataString(*created, "task", "id");
        bool found = false;
        const Overview current = Overview::fromJson(read->data);
        QVERIFY(current.tasks);
        for (const TaskItem &task : *current.tasks) {
            found = found || task.id == id;
        }
        QVERIFY(found);
    }

    void destroyingTheGatewayWithOpenCallsIsSafe() {
        auto gateway = std::make_unique<RustTrackerGateway>();
        bool answered = false;
        gateway->connectTo({false, QString()}, [&answered](const BridgeReply &) { answered = true; });
        gateway->refreshOverview(ago(86400), ago(-86400), ago(0),
                                 [&answered](const BridgeReply &) { answered = true; });
        gateway.reset();
        QTest::qWait(20);
        // The answers died with the gateway; what matters is that nothing crashed.
        Q_UNUSED(answered);
    }

    // Tasks

    void tasksCanBeCreatedRenamedArchivedAndRestored() {
        RustTrackerGateway gateway;
        QVERIFY(await([&](const Done &done) { gateway.connectTo({false, QString()}, done); }).ok);
        const QString id = createTask(gateway, "Write docs");
        QVERIFY(!id.isEmpty());
        std::optional<TaskItem> task = findTask(gateway, id);
        QVERIFY(task);
        QCOMPARE(task->name, QStringLiteral("Write docs"));
        QVERIFY(!task->archived);
        QVERIFY(!task->latestStart);

        const BridgeReply renamed =
            await([&](const Done &done) { gateway.renameTask(id, "Write docs", "Write more docs", ago(60), done); });
        QVERIFY2(renamed.ok, qPrintable(renamed.error));
        QCOMPARE(findTask(gateway, id)->name, QStringLiteral("Write more docs"));

        const BridgeReply archived =
            await([&](const Done &done) { gateway.archiveTask(id, "Write more docs", ago(50), done); });
        QVERIFY2(archived.ok, qPrintable(archived.error));
        QVERIFY(findTask(gateway, id)->archived);

        const BridgeReply restored = await([&](const Done &done) { gateway.unarchiveTask(id, ago(40), done); });
        QVERIFY2(restored.ok, qPrintable(restored.error));
        QVERIFY(!findTask(gateway, id)->archived);
    }

    void aRenameWithAStaleNameIsAConflictThatNeedsARefresh() {
        RustTrackerGateway gateway;
        QVERIFY(await([&](const Done &done) { gateway.connectTo({false, QString()}, done); }).ok);
        const QString id = createTask(gateway, "Original name");
        const BridgeReply reply =
            await([&](const Done &done) { gateway.renameTask(id, "Not the current name", "New name", ago(60), done); });
        QVERIFY(!reply.ok);
        QCOMPARE(reply.kind, QStringLiteral("conflict"));
        QVERIFY(reply.requiresRefresh);
        QVERIFY(!reply.uncertain);
        QCOMPARE(findTask(gateway, id)->name, QStringLiteral("Original name"));
    }

    void anUnknownTaskIsRejected() {
        RustTrackerGateway gateway;
        QVERIFY(await([&](const Done &done) { gateway.connectTo({false, QString()}, done); }).ok);
        const BridgeReply reply = await([&](const Done &done) { gateway.history("not-a-task", QString(), done); });
        QVERIFY(!reply.ok);
        QCOMPARE(reply.error, QStringLiteral("Invalid task ID"));
    }

    void inactiveTasksArePreviewedBeforeTheyAreArchived() {
        RustTrackerGateway gateway;
        QVERIFY(await([&](const Done &done) { gateway.connectTo({false, QString()}, done); }).ok);
        const QString id = createTask(gateway, "Never worked on");
        // A task nobody tracked counts as inactive from its creation, 30 days before this check.
        const QDateTime asOf = ago(-30 * 86400);
        const BridgeReply preview = await([&](const Done &done) { gateway.previewInactiveTasks(7, asOf, done); });
        QVERIFY2(preview.ok, qPrintable(preview.error));
        QCOMPARE(preview.data.toObject().value("inactiveDays").toInt(), 7);
        bool listed = false;
        for (const auto &task : preview.data.toObject().value("tasks").toArray()) {
            listed = listed || task.toObject().value("id").toString() == id;
        }
        QVERIFY(listed);
        const BridgeReply archived = await([&](const Done &done) { gateway.archiveInactiveTasks(7, asOf, done); });
        QVERIFY2(archived.ok, qPrintable(archived.error));
        QVERIFY(findTask(gateway, id)->archived);
    }

    void archivingInactiveTasksNeedsAPreviewFirst() {
        RustTrackerGateway gateway;
        QVERIFY(await([&](const Done &done) { gateway.connectTo({false, QString()}, done); }).ok);
        const BridgeReply reply = await([&](const Done &done) { gateway.archiveInactiveTasks(7, ago(0), done); });
        QVERIFY(!reply.ok);
    }

    void aNegativeInactivityPeriodIsRejectedByTheCore() {
        RustTrackerGateway gateway;
        QVERIFY(await([&](const Done &done) { gateway.connectTo({false, QString()}, done); }).ok);
        const BridgeReply reply = await([&](const Done &done) { gateway.previewInactiveTasks(-5, ago(0), done); });
        QVERIFY(!reply.ok);
        QCOMPARE(reply.error, QStringLiteral("inactivity period must be at least one day"));
    }

    // Tracking, the report and history

    void trackingStartsStopsAndShowsUpInTheOverviewAndHistory() {
        RustTrackerGateway gateway;
        QVERIFY(await([&](const Done &done) { gateway.connectTo({false, QString()}, done); }).ok);
        const QString first = createTask(gateway, "Tracked task");
        const QString second = createTask(gateway, "Second tracked task");

        // Idle: no worklog is expected.
        const BridgeReply started =
            await([&](const Done &done) { gateway.startTracking(first, QString(), ago(3600), done); });
        QVERIFY2(started.ok, qPrintable(started.error));
        const QString firstWorklog = dataString(started, "active", "id");
        QVERIFY(!firstWorklog.isEmpty());

        const Overview running = Overview::fromJson(overview(gateway).data);
        QVERIFY(running.trackingKnown);
        QVERIFY(running.running);
        QCOMPARE(running.running->id, firstWorklog);
        QCOMPARE(running.running->taskId, first);
        QVERIFY(running.running->isRunning());
        QVERIFY(running.report);
        QVERIFY(running.report->microseconds.value(first) >= qint64(3599) * 1000000);

        // Starting another task while one runs stops the running one at the same moment.
        const BridgeReply switched =
            await([&](const Done &done) { gateway.startTracking(second, firstWorklog, ago(1800), done); });
        QVERIFY2(switched.ok, qPrintable(switched.error));
        // The switch reports the worklog it stopped.
        QCOMPARE(dataString(switched, "stopped", "id"), firstWorklog);
        const QString secondWorklog = dataString(switched, "active", "id");

        // A start that expects a worklog that is not running is a conflict.
        const BridgeReply stale =
            await([&](const Done &done) { gateway.startTracking(first, firstWorklog, ago(900), done); });
        QVERIFY(!stale.ok);

        const BridgeReply stopped =
            await([&](const Done &done) { gateway.stopTracking(secondWorklog, ago(600), done); });
        QVERIFY2(stopped.ok, qPrintable(stopped.error));
        QVERIFY(stopped.data.toObject().value("didStop").toBool());
        // Stopping again finds nothing to stop, which is not an error.
        const BridgeReply again = await([&](const Done &done) { gateway.stopTracking(secondWorklog, ago(500), done); });
        QVERIFY(again.ok);
        QVERIFY(!again.data.toObject().value("didStop").toBool());

        const Overview idle = Overview::fromJson(overview(gateway).data);
        QVERIFY(idle.trackingKnown);
        QVERIFY(!idle.running);
        QVERIFY(idle.report);
        QVERIFY(idle.report->microseconds.value(first) >= qint64(1799) * 1000000);
        QVERIFY(idle.report->microseconds.value(second) >= qint64(1199) * 1000000);

        const BridgeReply history = await([&](const Done &done) { gateway.history(first, QString(), done); });
        QVERIFY2(history.ok, qPrintable(history.error));
        const std::optional<HistoryPage> page = HistoryPage::fromJson(history.data);
        QVERIFY(page);
        QCOMPARE(page->worklogs.size(), 1);
        QCOMPARE(page->worklogs.first().id, firstWorklog);
        QVERIFY(!page->worklogs.first().isRunning());
        QVERIFY(page->nextCursor.isEmpty());
        QVERIFY(!page->reset);
        const std::optional<TaskItem> tracked = findTask(gateway, first);
        QVERIFY(tracked->latestStart);
    }

    // Worklog changes

    void dailyNotesAreSavedReadAndGuardedByTheReviewedText() {
        RustTrackerGateway gateway;
        QVERIFY(await([&](const Done &done) { gateway.connectTo({false, QString()}, done); }).ok);
        const QString task = createTask(gateway, QStringLiteral("Note taking"));
        const QString date = QStringLiteral("2026-12-02");

        const BridgeReply saved = await([&](const Done &done) {
            gateway.saveDailyNote(task, date, QString(), QStringLiteral("Wrote the summary"), ago(0), done);
        });
        QVERIFY2(saved.ok, qPrintable(saved.error));
        QCOMPARE(saved.data.toObject().value("text").toString(), QStringLiteral("Wrote the summary"));

        const BridgeReply read = await([&](const Done &done) { gateway.dailyNotes(date, done); });
        QVERIFY2(read.ok, qPrintable(read.error));
        const QJsonArray notes = read.data.toArray();
        QCOMPARE(notes.size(), 1);
        QCOMPARE(notes.at(0).toObject().value("taskId").toString(), task);
        QCOMPARE(notes.at(0).toObject().value("date").toString(), date);
        QCOMPARE(notes.at(0).toObject().value("text").toString(), QStringLiteral("Wrote the summary"));

        // The empty reviewed text claims there was no note, which is no longer true.
        const BridgeReply stale = await([&](const Done &done) {
            gateway.saveDailyNote(task, date, QString(), QStringLiteral("Other text"), ago(0), done);
        });
        QVERIFY(!stale.ok);
        QCOMPARE(stale.kind, QStringLiteral("note_changed"));

        // Empty text deletes the note.
        const BridgeReply deleted = await([&](const Done &done) {
            gateway.saveDailyNote(task, date, QStringLiteral("Wrote the summary"), QString(), ago(0), done);
        });
        QVERIFY2(deleted.ok, qPrintable(deleted.error));
        QVERIFY(deleted.data.toObject().value("text").isNull());
        const BridgeReply afterDelete = await([&](const Done &done) { gateway.dailyNotes(date, done); });
        QVERIFY2(afterDelete.ok, qPrintable(afterDelete.error));
        QVERIFY(afterDelete.data.isArray());
        QVERIFY(afterDelete.data.toArray().isEmpty());
    }

    void aWorklogCanBeCorrectedMovedAndDeleted() {
        RustTrackerGateway gateway;
        QVERIFY(await([&](const Done &done) { gateway.connectTo({false, QString()}, done); }).ok);
        const QString source = createTask(gateway, "Worklog source");
        const QString target = createTask(gateway, "Worklog target");
        const BridgeReply started =
            await([&](const Done &done) { gateway.startTracking(source, QString(), ago(7000), done); });
        QVERIFY(started.ok);
        const QString worklogId = dataString(started, "active", "id");
        QVERIFY(await([&](const Done &done) { gateway.stopTracking(worklogId, ago(6000), done); }).ok);

        auto readLog = [&](const QString &taskId) {
            const std::optional<HistoryPage> page =
                HistoryPage::fromJson(await([&](const Done &done) { gateway.history(taskId, QString(), done); }).data);
            return page && !page->worklogs.isEmpty() ? std::optional<WorklogItem>(page->worklogs.first())
                                                     : std::nullopt;
        };

        std::optional<WorklogItem> log = readLog(source);
        QVERIFY(log);
        const QString newStart = Timestamps::format(ago(5000));
        const QString newEnd = Timestamps::format(ago(4000));
        // A correction with outdated expectations is refused.
        const BridgeReply refused = await([&](const Done &done) {
            gateway.correctWorklog(worklogId, newStart, newEnd, newStart, newEnd, ago(10), done);
        });
        QVERIFY(!refused.ok);
        const BridgeReply corrected = await([&](const Done &done) {
            gateway.correctWorklog(worklogId, log->startText, log->endText, newStart, newEnd, ago(10), done);
        });
        QVERIFY2(corrected.ok, qPrintable(corrected.error));
        log = readLog(source);
        QVERIFY(log);
        QCOMPARE(Timestamps::format(log->start), newStart);
        QCOMPARE(Timestamps::format(*log->end), newEnd);

        const BridgeReply candidates = await([&](const Done &done) { gateway.moveCandidates(source, "target", done); });
        QVERIFY2(candidates.ok, qPrintable(candidates.error));
        QCOMPARE(candidates.data.toArray().size(), 1);
        QCOMPARE(candidates.data.toArray().first().toObject().value("id").toString(), target);

        const BridgeReply moved = await([&](const Done &done) {
            gateway.moveWorklog(worklogId, source, log->startText, log->endText, target, done);
        });
        QVERIFY2(moved.ok, qPrintable(moved.error));
        QVERIFY(!readLog(source));
        log = readLog(target);
        QVERIFY(log);
        QCOMPARE(log->id, worklogId);

        // Deleting with the wrong task is refused; with the right expectations it works.
        const BridgeReply wrongTask = await(
            [&](const Done &done) { gateway.deleteWorklog(worklogId, source, log->startText, log->endText, done); });
        QVERIFY(!wrongTask.ok);
        const BridgeReply deleted = await(
            [&](const Done &done) { gateway.deleteWorklog(worklogId, target, log->startText, log->endText, done); });
        QVERIFY2(deleted.ok, qPrintable(deleted.error));
        QVERIFY(!readLog(target));
    }

    void aRunningWorklogCanBeCorrectedWithoutAnEnd() {
        RustTrackerGateway gateway;
        QVERIFY(await([&](const Done &done) { gateway.connectTo({false, QString()}, done); }).ok);
        const QString task = createTask(gateway, "Running correction");
        const BridgeReply started =
            await([&](const Done &done) { gateway.startTracking(task, QString(), ago(3000), done); });
        const QString worklogId = dataString(started, "active", "id");
        const QString startText = dataString(started, "active", "start");
        const QString newStart = Timestamps::format(ago(2500));
        // The empty end texts describe a running worklog.
        const BridgeReply corrected = await([&](const Done &done) {
            gateway.correctWorklog(worklogId, startText, QString(), newStart, QString(), ago(10), done);
        });
        QVERIFY2(corrected.ok, qPrintable(corrected.error));
        const Overview current = Overview::fromJson(overview(gateway).data);
        QVERIFY(current.running);
        QCOMPARE(Timestamps::format(current.running->start), newStart);
        QVERIFY(await([&](const Done &done) { gateway.stopTracking(worklogId, ago(5), done); }).ok);
    }

    void aCompletedWorklogCanBeSplitInPlace() {
        RustTrackerGateway gateway;
        QVERIFY(await([&](const Done &done) { gateway.connectTo({false, QString()}, done); }).ok);
        const QString task = createTask(gateway, "Completed split");
        const BridgeReply started =
            await([&](const Done &done) { gateway.startTracking(task, QString(), ago(5000), done); });
        const QString worklogId = dataString(started, "active", "id");
        QVERIFY(await([&](const Done &done) { gateway.stopTracking(worklogId, ago(4000), done); }).ok);
        const std::optional<HistoryPage> before =
            HistoryPage::fromJson(await([&](const Done &done) { gateway.history(task, QString(), done); }).data);
        QVERIFY(before);
        QCOMPARE(before->worklogs.size(), 1);
        const WorklogItem original = before->worklogs.first();
        const QDateTime splitAt = ago(4500);

        // An outdated expectation is refused with the error envelope.
        const BridgeReply refused = await([&](const Done &done) {
            gateway.splitWorklog(worklogId, task, original.startText, Timestamps::format(ago(3900)), splitAt, QString(),
                                 QString(), ago(10), done);
        });
        QVERIFY(!refused.ok);
        QCOMPARE(refused.kind, QStringLiteral("worklog_changed"));
        QVERIFY(refused.requiresRefresh);
        QVERIFY(!refused.uncertain);
        QVERIFY(!refused.error.isEmpty());

        const BridgeReply outside = await([&](const Done &done) {
            gateway.splitWorklog(worklogId, task, original.startText, original.endText, ago(3000), QString(), QString(),
                                 ago(10), done);
        });
        QVERIFY(!outside.ok);
        QCOMPARE(outside.kind, QStringLiteral("general"));
        QCOMPARE(outside.error, QStringLiteral("the split time must be earlier than the worklog end"));

        const BridgeReply split = await([&](const Done &done) {
            gateway.splitWorklog(worklogId, task, original.startText, original.endText, splitAt, QString(), QString(),
                                 ago(10), done);
        });
        QVERIFY2(split.ok, qPrintable(split.error));
        const std::optional<WorklogItem> earlier = WorklogItem::fromJson(split.data.toObject().value("earlier"));
        const std::optional<WorklogItem> later = WorklogItem::fromJson(split.data.toObject().value("later"));
        QVERIFY(earlier);
        QVERIFY(later);
        QCOMPARE(earlier->id, worklogId);
        QCOMPARE(earlier->taskId, task);
        QCOMPARE(earlier->start, original.start);
        QVERIFY(earlier->end);
        QCOMPARE(Timestamps::format(*earlier->end), Timestamps::format(splitAt));
        QVERIFY(later->id != worklogId);
        QCOMPARE(later->taskId, task);
        QCOMPARE(Timestamps::format(later->start), Timestamps::format(splitAt));
        QVERIFY(later->end == original.end);
        const std::optional<HistoryPage> after =
            HistoryPage::fromJson(await([&](const Done &done) { gateway.history(task, QString(), done); }).data);
        QVERIFY(after);
        QCOMPARE(after->worklogs.size(), 2);
    }

    void aRunningWorklogSplitCanMoveAHalfToAnotherTask() {
        RustTrackerGateway gateway;
        QVERIFY(await([&](const Done &done) { gateway.connectTo({false, QString()}, done); }).ok);
        const QString source = createTask(gateway, "Running split source");
        const QString target = createTask(gateway, "Running split target");
        const BridgeReply started =
            await([&](const Done &done) { gateway.startTracking(source, QString(), ago(3000), done); });
        const QString worklogId = dataString(started, "active", "id");
        const QString startText = dataString(started, "active", "start");
        auto split = [&](const QString &half, const QString &destination) {
            return await([&](const Done &done) {
                gateway.splitWorklog(worklogId, source, startText, QString(), ago(1000), half, destination, ago(10),
                                     done);
            });
        };

        // The half and the destination reach the bridge as given; an empty destination is absent.
        QCOMPARE(split("sideways", target).error, QStringLiteral("Invalid split half"));
        QCOMPARE(split("later", QString()).error, QStringLiteral("Invalid destination task ID"));

        const BridgeReply moved = split("later", target);
        QVERIFY2(moved.ok, qPrintable(moved.error));
        const std::optional<WorklogItem> earlier = WorklogItem::fromJson(moved.data.toObject().value("earlier"));
        const std::optional<WorklogItem> later = WorklogItem::fromJson(moved.data.toObject().value("later"));
        QVERIFY(earlier);
        QVERIFY(later);
        QCOMPARE(earlier->id, worklogId);
        QCOMPARE(earlier->taskId, source);
        QVERIFY(!earlier->isRunning());
        QCOMPARE(later->taskId, target);
        QVERIFY(later->isRunning());
        const Overview current = Overview::fromJson(overview(gateway).data);
        QVERIFY(current.running);
        QCOMPARE(current.running->id, later->id);
        QVERIFY(await([&](const Done &done) { gateway.stopTracking(later->id, ago(5), done); }).ok);
    }

    // Connections

    void testingAnUnreachableServerFailsAsUnavailable() {
        RustTrackerGateway gateway;
        const BridgeReply reply =
            await([&](const Done &done) { gateway.testConnection({true, "http://127.0.0.1:1"}, done); });
        QVERIFY(!reply.ok);
        QCOMPARE(reply.kind, QStringLiteral("unavailable"));
        QVERIFY(reply.error.contains("unavailable"));
    }

    void theServerUrlIsTrimmedBeforeItIsUsed() {
        RustTrackerGateway gateway;
        const BridgeReply reply =
            await([&](const Done &done) { gateway.testConnection({true, "  http://127.0.0.1:1\n"}, done); });
        QVERIFY(!reply.ok);
        QCOMPARE(reply.kind, QStringLiteral("unavailable"));
    }

    void testingAnInvalidServerUrlExplainsTheProblem() {
        RustTrackerGateway gateway;
        for (const QString &url : {QStringLiteral("not a url"), QString(), QStringLiteral("   ")}) {
            const BridgeReply reply = await([&](const Done &done) { gateway.testConnection({true, url}, done); });
            QVERIFY(!reply.ok);
            QVERIFY2(reply.error.contains("invalid tracker endpoint"), qPrintable(reply.error));
        }
    }

    void aFailingServerKeepsThePreviousConnection() {
        RustTrackerGateway gateway;
        QVERIFY(await([&](const Done &done) { gateway.connectTo({false, QString()}, done); }).ok);
        const QString id = createTask(gateway, "Survives a failed switch");
        const BridgeReply failed =
            await([&](const Done &done) { gateway.connectTo({true, "http://127.0.0.1:1"}, done); });
        QVERIFY(!failed.ok);
        QCOMPARE(failed.kind, QStringLiteral("unavailable"));
        // The local database is still the open connection.
        const std::optional<TaskItem> task = findTask(gateway, id);
        QVERIFY(task);
        QCOMPARE(task->name, QStringLiteral("Survives a failed switch"));
        QVERIFY(await([&](const Done &done) { gateway.createTask("Still writable", ago(30), done); }).ok);
    }

    void aFailedFirstConnectionLeavesTheGatewayDisconnected() {
        RustTrackerGateway gateway;
        QVERIFY(!await([&](const Done &done) { gateway.connectTo({true, "http://127.0.0.1:1"}, done); }).ok);
        QCOMPARE(overview(gateway).error, QStringLiteral("Database is not open"));
    }
};

REGISTER_TEST(RustTrackerGatewayTests)
#include "RustTrackerGatewayTests.moc"
