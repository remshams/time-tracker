#include <QJsonArray>
#include <QJsonObject>
#include <QLocale>
#include <QSignalSpy>
#include <QTest>

#include "FakeTrackerGateway.h"
#include "Features/DailyNotes/DailyNotesStore.h"
#include "Features/DailyTotals/DailyTotalsStore.h"
#include "Features/TaskCatalog/TaskCatalogStore.h"
#include "Features/Tracking/TrackingStore.h"
#include "TestRegistry.h"
#include "TestSupport.h"

using namespace TestSupport;

namespace {

constexpr qint64 second = 1000000;

// Seconds of a duration, in 64 bits from the start.
constexpr qint64 duration(qint64 hours, qint64 minutes, qint64 seconds = 0) {
    return hours * 3600 + minutes * 60 + seconds;
}

TaskItem item(const QString &id, const QString &name, bool archived = false) {
    TaskItem task;
    task.id = id;
    task.name = name;
    task.archived = archived;
    return task;
}

QJsonObject note(const QString &taskId, const QString &text, const QString &date = QStringLiteral("2026-11-10")) {
    return {{QStringLiteral("taskId"), taskId}, {QStringLiteral("date"), date}, {QStringLiteral("text"), text}};
}

BridgeReply notesReply(const QJsonArray &notes) {
    return BridgeReply::success(notes);
}

BridgeReply savedReply(const QString &taskId, const QJsonValue &text,
                       const QString &date = QStringLiteral("2026-11-10")) {
    return BridgeReply::success(QJsonObject{
        {QStringLiteral("taskId"), taskId}, {QStringLiteral("date"), date}, {QStringLiteral("text"), text}});
}

QString repeated(int count) {
    return QString(count, QLatin1Char('x'));
}

// The clock shows 12:00 UTC, 13:00 in the test zone (UTC+1), on 10 November.
struct Fixture {
    FakeTrackerGateway gateway;
    TestClock test{"2026-11-10T12:00:00.000Z"};
    TaskCatalogStore catalog{test.clock()};
    TrackingStore tracking{&gateway, test.clock()};
    DailyTotalsStore totals{&catalog, &tracking, test.clock()};
    QStringList copied;
    DailyNotesStore notes{&gateway, &catalog,     &tracking,
                          &totals,  test.clock(), [this](const QString &text) { copied.append(text); }};

    Fixture() {
        catalog.accept({item("a", "Billing"), item("b", "Code review"), item("c", "Sprint planning"),
                        item("d", "Legacy cleanup", true), item("e", "Idle task")});
        tracking.accept(std::nullopt);
        report({{"a", duration(3, 14, 42) * second},
                {"b", duration(1, 30) * second},
                {"c", duration(0, 45, 5) * second},
                {"d", duration(0, 30) * second}});
    }

    void report(const QHash<QString, qint64> &microseconds,
                const QString &cutoff = QStringLiteral("2026-11-10T12:00:00.000Z")) {
        DailyReport value;
        value.cutoff = utc(cutoff);
        value.microseconds = microseconds;
        totals.accept(value);
    }

    // Reads the notes and answers with `stored`.
    void load(const QJsonArray &stored = {}) {
        notes.reload();
        QVERIFY(gateway.respond("dailyNotes", notesReply(stored)));
    }
};

} // namespace

class DailyNotesStoreTests : public QObject {
    Q_OBJECT
    QLocale defaultLocale;
private slots:
    void initTestCase() {
        defaultLocale = QLocale();
        QLocale::setDefault(QLocale(QLocale::English, QLocale::UnitedStates));
    }
    void cleanupTestCase() { QLocale::setDefault(defaultLocale); }

    // Rows

    void rowsListTasksWithTimeByDurationThenName() {
        Fixture f;
        QCOMPARE(f.notes.rowIds(), QStringList({"a", "b", "c", "d"}));
        QCOMPARE(f.notes.totalCount(), 4);
        // An equal time puts the task names in order.
        f.report({{"a", 60 * second}, {"c", 60 * second}, {"b", 60 * second}});
        QCOMPARE(f.notes.rowIds(), QStringList({"a", "b", "c"}));
    }

    void aRowCarriesWhatThePageShows() {
        Fixture f;
        f.load({note("a", "Moved endpoints")});
        const QVariantMap billing = f.notes.row("a");
        QCOMPARE(billing.value("name").toString(), QStringLiteral("Billing"));
        QCOMPARE(billing.value("duration").toString(), QStringLiteral("3h 15m"));
        QCOMPARE(billing.value("seconds").toLongLong(), duration(3, 14, 42));
        QCOMPARE(billing.value("note").toString(), QStringLiteral("Moved endpoints"));
        QVERIFY(!billing.value("archived").toBool());
        QVERIFY(!billing.value("running").toBool());
        QVERIFY(!billing.value("colorName").toString().isEmpty());
        QVERIFY(f.notes.row("d").value("archived").toBool());
        QVERIFY(f.notes.row("e").isEmpty());
    }

    void theRunningTaskIsMarkedAndKeepsGrowing() {
        Fixture f;
        f.tracking.accept(WorklogItem::fromJson(worklogJson("w1", "c", "2026-11-10T11:00:00.000Z")));
        QVERIFY(f.notes.row("c").value("running").toBool());
        QCOMPARE(f.notes.row("c").value("duration").toString(), QStringLiteral("45m"));
        QSignalSpy rows(&f.notes, &DailyNotesStore::rowsChanged);
        QSignalSpy ids(&f.notes, &DailyNotesStore::rowIdsChanged);
        f.test.advanceTo("2026-11-10T12:30:00.000Z");
        QCOMPARE(f.notes.row("c").value("duration").toString(), QStringLiteral("1h 15m"));
        QVERIFY(rows.count() > 0);
        // c passed nobody's time yet... until it passes Code review's 1h 30m.
        QCOMPARE(ids.count(), 0);
        f.test.advanceTo("2026-11-10T13:00:00.000Z");
        QCOMPARE(f.notes.rowIds(), QStringList({"a", "c", "b", "d"}));
        QCOMPARE(ids.count(), 1);
    }

    void onlyTasksWithTimeHaveRows() {
        Fixture f;
        QVERIFY(f.notes.hasTime("a"));
        QVERIFY(f.notes.hasTime("d"));
        QVERIFY(!f.notes.hasTime("e"));
        QVERIFY(!f.notes.hasTime("unknown"));
    }

    // Reading

    void reloadReadsTheLocalDate() {
        Fixture f;
        f.notes.reload();
        QCOMPARE(f.gateway.lastArgs("dailyNotes"), QStringList({"2026-11-10"}));
        QCOMPARE(f.notes.date(), QStringLiteral("2026-11-10"));
    }

    void readNotesCountAsDone() {
        Fixture f;
        QVERIFY(!f.notes.known());
        f.load({note("a", "Moved"), note("c", "Planned"), note("e", "A note without time today")});
        QVERIFY(f.notes.known());
        QCOMPARE(f.notes.doneCount(), 2);
        QCOMPARE(f.notes.totalCount(), 4);
    }

    void aFailedReadShowsItsErrorAndKeepsTheNotes() {
        Fixture f;
        f.load({note("a", "Moved")});
        f.notes.reload();
        QVERIFY(f.gateway.respond("dailyNotes", BridgeReply::failure("The server needs an update")));
        QCOMPARE(f.notes.loadError(), QStringLiteral("The server needs an update"));
        QCOMPARE(f.notes.row("a").value("note").toString(), QStringLiteral("Moved"));
        f.load({note("a", "Moved")});
        QVERIFY(f.notes.loadError().isEmpty());
    }

    void overlappingReadsRunOnceMore() {
        Fixture f;
        f.notes.reload();
        f.notes.reload();
        f.notes.reload();
        QCOMPARE(f.gateway.count("dailyNotes"), 1);
        QVERIFY(f.gateway.respond("dailyNotes", notesReply({})));
        QCOMPARE(f.gateway.count("dailyNotes"), 2);
        QVERIFY(f.gateway.respond("dailyNotes", notesReply({})));
        QCOMPARE(f.gateway.count("dailyNotes"), 2);
    }

    void resetForgetsTheNotesAndDropsALateAnswer() {
        Fixture f;
        f.load({note("a", "Moved")});
        f.notes.reload();
        f.notes.reset();
        QVERIFY(!f.notes.known());
        QCOMPARE(f.notes.doneCount(), 0);
        // The old source's answer arrives late; the store reads the new source instead.
        QVERIFY(f.gateway.respond("dailyNotes", notesReply({note("a", "Old source")})));
        QVERIFY(!f.notes.known());
        QCOMPARE(f.gateway.count("dailyNotes"), 3);
    }

    // Subtitle

    void theSubtitleCountsMissingNotes() {
        Fixture f;
        // 3h 15m + 1h 30m + 45m + 30m of rounded rows.
        QCOMPARE(f.notes.subtitle(), QStringLiteral("Tuesday, 10 November · 6h 0m"));
        f.load({note("a", "Moved"), note("b", "Reviewed"), note("c", "Planned")});
        QCOMPARE(f.notes.subtitle(), QStringLiteral("Tuesday, 10 November · 6h 0m · 1 note missing"));
        f.load({note("a", "Moved")});
        QCOMPARE(f.notes.subtitle(), QStringLiteral("Tuesday, 10 November · 6h 0m · 3 notes missing"));
        f.load({note("a", "Moved"), note("b", "Reviewed"), note("c", "Planned"), note("d", "Removed")});
        QCOMPARE(f.notes.subtitle(), QStringLiteral("Tuesday, 10 November · 6h 0m · all notes written"));
    }

    void anEmptyDaySaysNothingWasTracked() {
        Fixture f;
        f.report({});
        QCOMPARE(f.notes.subtitle(), QStringLiteral("Tuesday, 10 November · nothing tracked yet"));
        QCOMPARE(f.notes.totalCount(), 0);
    }

    void unknownTotalsShowOnlyTheDate() {
        Fixture f;
        f.totals.reset();
        QCOMPARE(f.notes.subtitle(), QStringLiteral("Tuesday, 10 November"));
    }

    // Drafts

    void editStartsADraftWithTheStoredNote() {
        Fixture f;
        f.load({note("a", "Moved")});
        QVERIFY(f.notes.edit("a"));
        QCOMPARE(f.notes.editingTaskId(), QStringLiteral("a"));
        QCOMPARE(f.notes.draft(), QStringLiteral("Moved"));
        f.notes.setDraft("Moved more");
        // Editing the same task again keeps the draft.
        QVERIFY(f.notes.edit("a"));
        QCOMPARE(f.notes.draft(), QStringLiteral("Moved more"));
    }

    void editingAnotherTaskEndsAnUnchangedDraft() {
        Fixture f;
        f.load({note("a", "Moved")});
        f.notes.edit("a");
        QVERIFY(f.notes.edit("b"));
        QCOMPARE(f.notes.editingTaskId(), QStringLiteral("b"));
        QCOMPARE(f.notes.draft(), QString());
        QCOMPARE(f.gateway.count("saveDailyNote"), 0);
    }

    void editingAnotherTaskSavesAChangedDraftFirst() {
        Fixture f;
        f.load();
        QSignalSpy saved(&f.notes, &DailyNotesStore::saved);
        f.notes.edit("a");
        f.notes.setDraft("Moved");
        QVERIFY(f.notes.edit("b"));
        QCOMPARE(f.notes.editingTaskId(), QStringLiteral("a"));
        QVERIFY(f.notes.saving());
        QVERIFY(f.gateway.respond("saveDailyNote", savedReply("a", "Moved")));
        QCOMPARE(f.notes.editingTaskId(), QStringLiteral("b"));
        QCOMPARE(f.notes.row("a").value("note").toString(), QStringLiteral("Moved"));
        // The dialog stays open for the next task.
        QCOMPARE(saved.count(), 0);
    }

    void editingAnotherTaskKeepsADraftThatFailedToSave() {
        Fixture f;
        f.load();
        f.notes.edit("a");
        f.notes.setDraft("Moved");
        QVERIFY(f.notes.edit("b"));
        f.gateway.respond("saveDailyNote", BridgeReply::failure("The note changed", "note_changed"));
        QCOMPARE(f.notes.editingTaskId(), QStringLiteral("a"));
        QCOMPARE(f.notes.draft(), QStringLiteral("Moved"));
        QVERIFY(f.notes.conflict());
    }

    void editWaitsForTheHiddenDraftsSaveAndStartsAfterIt() {
        Fixture f;
        f.load();
        QString editingWhenFinished = QStringLiteral("none");
        connect(&f.notes, &DailyNotesStore::saveFinished, &f.notes,
                [&] { editingWhenFinished = f.notes.editingTaskId(); });
        f.notes.edit("a");
        f.notes.setDraft("Moved");
        QVERIFY(f.notes.edit("b"));
        QCOMPARE(editingWhenFinished, QStringLiteral("none"));
        QVERIFY(f.gateway.respond("saveDailyNote", savedReply("a", "Moved")));
        // The dialog opens once the save is done, on the task it was asked for.
        QCOMPARE(editingWhenFinished, QStringLiteral("b"));
    }

    void editWaitingForAFailedSaveFinishesOnTheOldDraft() {
        Fixture f;
        f.load();
        QString editingWhenFinished;
        connect(&f.notes, &DailyNotesStore::saveFinished, &f.notes,
                [&] { editingWhenFinished = f.notes.editingTaskId(); });
        f.notes.edit("a");
        f.notes.setDraft("Moved");
        QVERIFY(f.notes.edit("b"));
        QVERIFY(f.gateway.respond("saveDailyNote", BridgeReply::failure("The note changed", "note_changed")));
        QCOMPARE(editingWhenFinished, QStringLiteral("a"));
        QVERIFY(f.notes.conflict());
    }

    void editPastADraftOverTheLimitStartsNoSave() {
        Fixture f;
        f.load();
        QSignalSpy finished(&f.notes, &DailyNotesStore::saveFinished);
        f.notes.edit("a");
        f.notes.setDraft(repeated(2001));
        // The dialog sees no running save, so it opens at once on the old draft with its error.
        QVERIFY(f.notes.edit("b"));
        QVERIFY(!f.notes.saving());
        QCOMPARE(f.notes.editingTaskId(), QStringLiteral("a"));
        QCOMPARE(f.notes.saveError(), QStringLiteral("A note can have at most 2,000 characters."));
        QCOMPARE(f.gateway.count("saveDailyNote"), 0);
        QCOMPARE(finished.count(), 0);
    }

    void aResetDuringASaveFinishesIt() {
        Fixture f;
        f.load();
        QSignalSpy finished(&f.notes, &DailyNotesStore::saveFinished);
        f.notes.edit("a");
        f.notes.setDraft("Moved");
        f.notes.save();
        f.notes.reset();
        QCOMPARE(finished.count(), 1);
        QVERIFY(f.notes.editingTaskId().isEmpty());
    }

    void editDuringASaveSaysToWait() {
        Fixture f;
        f.load();
        f.notes.edit("a");
        f.notes.setDraft("Moved");
        f.notes.save();
        QVERIFY(!f.notes.edit("b"));
        f.notes.hintWhyNoEdit();
        QCOMPARE(f.notes.message(), QStringLiteral("Wait until the note is saved."));
        QVERIFY(f.notes.messageIsHint());
        f.gateway.respond("saveDailyNote", savedReply("a", "Moved"));
        QVERIFY(!f.notes.edit("e"));
        f.notes.hintWhyNoEdit();
        QCOMPARE(f.notes.message(), QStringLiteral("Only tasks with time today take a note."));
    }

    void aNextRowThatLostItsTimeClosesTheDialog() {
        Fixture f;
        f.load();
        QSignalSpy saved(&f.notes, &DailyNotesStore::saved);
        f.notes.edit("a");
        f.notes.setDraft("Moved");
        QVERIFY(f.notes.edit("b"));
        f.report({{"a", duration(3, 14, 42) * second}});
        QVERIFY(f.gateway.respond("saveDailyNote", savedReply("a", "Moved")));
        QVERIFY(f.notes.editingTaskId().isEmpty());
        QCOMPARE(saved.count(), 1);
    }

    void leavingEndsAnUnchangedDraft() {
        Fixture f;
        f.load({note("a", "Moved")});
        f.notes.edit("a");
        f.notes.leave();
        QVERIFY(f.notes.editingTaskId().isEmpty());
        QCOMPARE(f.gateway.count("saveDailyNote"), 0);
    }

    void leavingSavesAChangedDraft() {
        Fixture f;
        f.load();
        f.notes.edit("a");
        f.notes.setDraft("Moved");
        f.notes.leave();
        QVERIFY(f.notes.saving());
        QVERIFY(f.gateway.respond("saveDailyNote", savedReply("a", "Moved")));
        QVERIFY(f.notes.editingTaskId().isEmpty());
        QCOMPARE(f.notes.row("a").value("note").toString(), QStringLiteral("Moved"));
    }

    void leavingKeepsADraftThatFailedToSave() {
        Fixture f;
        f.load();
        f.notes.edit("a");
        f.notes.setDraft("Moved");
        f.notes.leave();
        QVERIFY(f.gateway.respond("saveDailyNote", BridgeReply::failure("The note changed", "note_changed")));
        QCOMPARE(f.notes.editingTaskId(), QStringLiteral("a"));
        QCOMPARE(f.notes.draft(), QStringLiteral("Moved"));
        QVERIFY(f.notes.conflict());
    }

    void leavingWithoutADraftDoesNothing() {
        Fixture f;
        f.load();
        QSignalSpy saved(&f.notes, &DailyNotesStore::saved);
        f.notes.leave();
        QCOMPARE(saved.count(), 0);
        QCOMPARE(f.gateway.count("saveDailyNote"), 0);
    }

    void leavingAfterMidnightMovesToTheNewDay() {
        Fixture f;
        f.test.advanceTo("2026-11-10T22:50:00.000Z");
        f.load();
        f.notes.edit("b");
        f.test.advanceTo("2026-11-10T23:05:00.000Z");
        f.notes.leave();
        QCOMPARE(f.notes.date(), QStringLiteral("2026-11-11"));
    }

    void aDraftStartedBeforeTheFirstReadTakesTheStoredNote() {
        Fixture f;
        f.notes.reload();
        QVERIFY(f.notes.edit("a"));
        QCOMPARE(f.notes.draft(), QString());
        QVERIFY(f.gateway.respond("dailyNotes", notesReply({note("a", "Moved")})));
        QCOMPARE(f.notes.draft(), QStringLiteral("Moved"));
        f.notes.setDraft("Moved more");
        f.notes.save();
        QCOMPARE(f.gateway.lastArgs("saveDailyNote").at(2), QStringLiteral("Moved"));
    }

    void anEditedDraftKeepsItsTextWhenTheFirstReadArrives() {
        Fixture f;
        f.notes.reload();
        f.notes.edit("a");
        f.notes.setDraft("Mine");
        QVERIFY(f.gateway.respond("dailyNotes", notesReply({note("a", "Moved")})));
        QCOMPARE(f.notes.draft(), QStringLiteral("Mine"));
    }

    void aTaskWithoutTimeTodayTakesNoDraft() {
        Fixture f;
        QVERIFY(!f.notes.edit("e"));
        QVERIFY(f.notes.editingTaskId().isEmpty());
    }

    void saveSendsTheNoteTheUserSawAsExpected() {
        Fixture f;
        f.load({note("a", "Moved")});
        f.notes.edit("a");
        f.notes.setDraft("  Moved\r\nFixed rounding \n");
        f.notes.save();
        QVERIFY(f.notes.saving());
        QVERIFY(!f.notes.canSave());
        QCOMPARE(f.gateway.lastArgs("saveDailyNote"),
                 QStringList({"a", "2026-11-10", "Moved", "Moved\nFixed rounding", "2026-11-10T12:00:00.000Z"}));
    }

    void aNewNoteExpectsNone() {
        Fixture f;
        f.load();
        f.notes.edit("b");
        f.notes.setDraft("Reviewed");
        f.notes.save();
        QCOMPARE(f.gateway.lastArgs("saveDailyNote").at(2), QString());
    }

    void aSavedNoteShowsAndTheNotesReload() {
        Fixture f;
        f.load();
        QSignalSpy saved(&f.notes, &DailyNotesStore::saved);
        f.notes.edit("b");
        f.notes.setDraft("Reviewed");
        f.notes.save();
        QVERIFY(f.gateway.respond("saveDailyNote", savedReply("b", "Reviewed")));
        QVERIFY(!f.notes.saving());
        QVERIFY(f.notes.editingTaskId().isEmpty());
        QCOMPARE(f.notes.row("b").value("note").toString(), QStringLiteral("Reviewed"));
        QCOMPARE(f.notes.doneCount(), 1);
        QCOMPARE(saved.count(), 1);
        QCOMPARE(f.gateway.count("dailyNotes"), 2);
    }

    void savingEmptyTextDeletesTheNote() {
        Fixture f;
        f.load({note("a", "Moved")});
        f.notes.edit("a");
        f.notes.setDraft("   ");
        f.notes.save();
        QCOMPARE(f.gateway.lastArgs("saveDailyNote").at(3), QString());
        QVERIFY(f.gateway.respond("saveDailyNote", savedReply("a", QJsonValue::Null)));
        QCOMPARE(f.notes.row("a").value("note").toString(), QString());
        QCOMPARE(f.notes.doneCount(), 0);
    }

    void savingTheSameTextChangesNothing() {
        Fixture f;
        f.load({note("a", "Moved")});
        QSignalSpy saved(&f.notes, &DailyNotesStore::saved);
        f.notes.edit("a");
        f.notes.setDraft("Moved  \n");
        f.notes.save();
        QCOMPARE(f.gateway.count("saveDailyNote"), 0);
        QVERIFY(f.notes.editingTaskId().isEmpty());
        QCOMPARE(saved.count(), 1);
    }

    void aChangedNoteKeepsTheDraftAndReportsTheConflict() {
        Fixture f;
        f.load();
        QSignalSpy saved(&f.notes, &DailyNotesStore::saved);
        f.notes.edit("b");
        f.notes.setDraft("Reviewed the PR");
        f.notes.save();
        QVERIFY(f.gateway.respond("saveDailyNote", BridgeReply::failure("The note changed", "note_changed")));
        QVERIFY(f.notes.conflict());
        QVERIFY(f.notes.saveError().isEmpty());
        QCOMPARE(f.notes.editingTaskId(), QStringLiteral("b"));
        QCOMPARE(f.notes.draft(), QStringLiteral("Reviewed the PR"));
        QCOMPARE(saved.count(), 0);
        // The notes reload, but the draft and the note it expects stay.
        QCOMPARE(f.gateway.count("dailyNotes"), 2);
        QVERIFY(f.gateway.respond("dailyNotes", notesReply({note("b", "Written elsewhere")})));
        QVERIFY(f.notes.conflict());
        QCOMPARE(f.notes.draft(), QStringLiteral("Reviewed the PR"));
        f.notes.save();
        QCOMPARE(f.gateway.lastArgs("saveDailyNote").at(2), QString());
        f.gateway.respond("saveDailyNote", BridgeReply::failure("The note changed", "note_changed"));
        f.notes.discard();
        QCOMPARE(f.notes.row("b").value("note").toString(), QStringLiteral("Written elsewhere"));
    }

    void reloadAfterAConflictPutsTheStoredNoteIntoTheDraft() {
        Fixture f;
        f.load();
        f.notes.edit("b");
        f.notes.setDraft("Mine");
        f.notes.save();
        f.gateway.respond("saveDailyNote", BridgeReply::failure("The note changed", "note_changed"));
        f.notes.reloadAfterConflict();
        QVERIFY(f.gateway.respond("dailyNotes", notesReply({note("b", "Written elsewhere")})));
        QVERIFY(!f.notes.conflict());
        QCOMPARE(f.notes.draft(), QStringLiteral("Written elsewhere"));
        // The next save expects the note that is stored now.
        f.notes.setDraft("Written elsewhere, then mine");
        f.notes.save();
        QCOMPARE(f.gateway.lastArgs("saveDailyNote").at(2), QStringLiteral("Written elsewhere"));
    }

    void aFailedReloadAfterAConflictKeepsTheConflictAndReportsTheReadError() {
        Fixture f;
        f.load();
        f.notes.edit("b");
        f.notes.setDraft("Mine");
        f.notes.save();
        f.gateway.respond("saveDailyNote", BridgeReply::failure("The note changed", "note_changed"));
        f.gateway.respond("dailyNotes", notesReply({}));
        f.notes.reloadAfterConflict();
        QVERIFY(f.gateway.respond("dailyNotes", BridgeReply::failure("Server unreachable")));
        // The editor shows both, and Reload can be pressed again.
        QVERIFY(f.notes.conflict());
        QCOMPARE(f.notes.loadError(), QStringLiteral("Server unreachable"));
        QCOMPARE(f.notes.draft(), QStringLiteral("Mine"));
        f.notes.reloadAfterConflict();
        QVERIFY(f.gateway.respond("dailyNotes", notesReply({note("b", "Written elsewhere")})));
        QVERIFY(!f.notes.conflict());
        QVERIFY(f.notes.loadError().isEmpty());
        QCOMPARE(f.notes.draft(), QStringLiteral("Written elsewhere"));
    }

    void reloadAfterAConflictLeavesADraftOpenedSinceAlone() {
        Fixture f;
        f.load({note("c", "Planned")});
        f.notes.edit("b");
        f.notes.setDraft("Mine");
        f.notes.save();
        f.gateway.respond("saveDailyNote", BridgeReply::failure("The note changed", "note_changed"));
        f.gateway.respond("dailyNotes", notesReply({note("b", "Written elsewhere"), note("c", "Planned")}));
        f.notes.reloadAfterConflict();
        f.notes.discard();
        f.notes.edit("c");
        f.notes.setDraft("Planned the sprint");
        QVERIFY(f.gateway.respond("dailyNotes", notesReply({note("b", "Written elsewhere"), note("c", "Planned")})));
        QCOMPARE(f.notes.editingTaskId(), QStringLiteral("c"));
        QCOMPARE(f.notes.draft(), QStringLiteral("Planned the sprint"));
        // The draft still expects the note it started from.
        f.notes.save();
        QCOMPARE(f.gateway.lastArgs("saveDailyNote").at(2), QStringLiteral("Planned"));
    }

    void reloadAfterAConflictKeepsTextTypedWhileTheReadRuns() {
        Fixture f;
        f.load();
        f.notes.edit("b");
        f.notes.setDraft("Mine");
        f.notes.save();
        f.gateway.respond("saveDailyNote", BridgeReply::failure("The note changed", "note_changed"));
        f.gateway.respond("dailyNotes", notesReply({note("b", "Written elsewhere")}));
        f.notes.reloadAfterConflict();
        f.notes.setDraft("Mine, and more");
        QVERIFY(f.gateway.respond("dailyNotes", notesReply({note("b", "Written elsewhere")})));
        QCOMPARE(f.notes.draft(), QStringLiteral("Mine, and more"));
        // The conflict stays, so Reload can still take the stored note.
        QVERIFY(f.notes.conflict());
        QCOMPARE(f.notes.row("b").value("note").toString(), QStringLiteral("Written elsewhere"));
        f.notes.reloadAfterConflict();
        QVERIFY(f.gateway.respond("dailyNotes", notesReply({note("b", "Written elsewhere")})));
        QCOMPARE(f.notes.draft(), QStringLiteral("Written elsewhere"));
        QVERIFY(!f.notes.conflict());
    }

    void reloadWithoutADraftDoesNothingToTheNextDraft() {
        Fixture f;
        f.load({note("b", "Reviewed")});
        f.notes.reloadAfterConflict();
        QCOMPARE(f.gateway.count("dailyNotes"), 1);
    }

    void aPlainReloadKeepsTheDraft() {
        Fixture f;
        f.load();
        f.notes.edit("b");
        f.notes.setDraft("Mine");
        f.load({note("b", "Written elsewhere")});
        QCOMPARE(f.notes.draft(), QStringLiteral("Mine"));
    }

    void anotherFailureShowsItsMessage() {
        Fixture f;
        f.load();
        f.notes.edit("b");
        f.notes.setDraft("Reviewed");
        f.notes.save();
        f.gateway.respond("saveDailyNote", BridgeReply::failure("Server unreachable", "unavailable"));
        QVERIFY(!f.notes.conflict());
        QCOMPARE(f.notes.saveError(), QStringLiteral("Server unreachable"));
        QCOMPARE(f.notes.draft(), QStringLiteral("Reviewed"));
        // Typing clears the message.
        f.notes.setDraft("Reviewed it");
        QVERIFY(f.notes.saveError().isEmpty());
    }

    void anUncertainSaveSaysItMayHaveBeenStored() {
        Fixture f;
        f.load();
        f.notes.edit("b");
        f.notes.setDraft("Reviewed");
        f.notes.save();
        BridgeReply reply = BridgeReply::failure("Timed out", "unavailable");
        reply.uncertain = true;
        f.gateway.respond("saveDailyNote", reply);
        QVERIFY(f.notes.saveError().contains(QStringLiteral("may have been saved")));
        QVERIFY(f.notes.uncertain());
        QVERIFY(!f.notes.conflict());
        // Typing keeps the message, because Reload still applies.
        f.notes.setDraft("Reviewed it");
        QVERIFY(f.notes.saveError().contains(QStringLiteral("Reload")));
        f.notes.setDraft("Reviewed");
    }

    void reloadAfterAStoredUncertainSaveKeepsTheDraftAndExpectsIt() {
        Fixture f;
        f.load();
        QSignalSpy saved(&f.notes, &DailyNotesStore::saved);
        f.notes.edit("b");
        f.notes.setDraft("Reviewed");
        f.notes.save();
        BridgeReply reply = BridgeReply::failure("Timed out", "unavailable");
        reply.uncertain = true;
        f.gateway.respond("saveDailyNote", reply);
        f.notes.reloadAfterConflict();
        QVERIFY(f.gateway.respond("dailyNotes", notesReply({note("b", "Reviewed")})));
        QVERIFY(!f.notes.uncertain());
        QVERIFY(f.notes.saveError().isEmpty());
        QCOMPARE(f.notes.draft(), QStringLiteral("Reviewed"));
        // The draft matches what is stored, so saving only closes it.
        f.notes.save();
        QCOMPARE(f.gateway.count("saveDailyNote"), 1);
        QVERIFY(f.notes.editingTaskId().isEmpty());
        QCOMPARE(saved.count(), 1);
    }

    void reloadAfterALostUncertainSaveKeepsTheDraftToSaveAgain() {
        Fixture f;
        f.load();
        f.notes.edit("b");
        f.notes.setDraft("Reviewed");
        f.notes.save();
        BridgeReply reply = BridgeReply::failure("Timed out", "unavailable");
        reply.uncertain = true;
        f.gateway.respond("saveDailyNote", reply);
        f.notes.reloadAfterConflict();
        QVERIFY(f.gateway.respond("dailyNotes", notesReply({})));
        QCOMPARE(f.notes.draft(), QStringLiteral("Reviewed"));
        f.notes.save();
        QCOMPARE(f.gateway.count("saveDailyNote"), 2);
        QCOMPARE(f.gateway.lastArgs("saveDailyNote").at(2), QString());
    }

    void reloadAfterAnUncertainSaveShowsANoteAnotherClientStored() {
        Fixture f;
        f.load({note("b", "Before")});
        f.notes.edit("b");
        f.notes.setDraft("Reviewed");
        f.notes.save();
        BridgeReply reply = BridgeReply::failure("Timed out", "unavailable");
        reply.uncertain = true;
        f.gateway.respond("saveDailyNote", reply);
        f.notes.reloadAfterConflict();
        QVERIFY(f.gateway.respond("dailyNotes", notesReply({note("b", "Other client")})));
        QVERIFY(!f.notes.uncertain());
        QVERIFY(f.notes.conflict());
        QCOMPARE(f.notes.draft(), QStringLiteral("Reviewed"));
        // A save still expects the note the user saw, so it can't replace the other client's text.
        f.notes.save();
        QCOMPARE(f.gateway.lastArgs("saveDailyNote").at(2), QStringLiteral("Before"));
    }

    void reloadAfterAnUncertainSaveThenShowsTheOtherClientsNote() {
        Fixture f;
        f.load({note("b", "Before")});
        f.notes.edit("b");
        f.notes.setDraft("Reviewed");
        f.notes.save();
        BridgeReply reply = BridgeReply::failure("Timed out", "unavailable");
        reply.uncertain = true;
        f.gateway.respond("saveDailyNote", reply);
        f.notes.reloadAfterConflict();
        QVERIFY(f.gateway.respond("dailyNotes", notesReply({note("b", "Other client")})));
        // The second Reload is the conflict's: it replaces the draft with the stored note.
        f.notes.reloadAfterConflict();
        QVERIFY(f.gateway.respond("dailyNotes", notesReply({note("b", "Other client")})));
        QCOMPARE(f.notes.draft(), QStringLiteral("Other client"));
        QVERIFY(!f.notes.conflict());
    }

    void aFailedReloadAfterAnUncertainSaveKeepsTheMessage() {
        Fixture f;
        f.load();
        f.notes.edit("b");
        f.notes.setDraft("Reviewed");
        f.notes.save();
        BridgeReply reply = BridgeReply::failure("Timed out", "unavailable");
        reply.uncertain = true;
        f.gateway.respond("saveDailyNote", reply);
        f.notes.reloadAfterConflict();
        QVERIFY(f.gateway.respond("dailyNotes", BridgeReply::failure("Server unreachable")));
        QVERIFY(f.notes.uncertain());
        QVERIFY(!f.notes.saveError().isEmpty());
    }

    void aSaveOverTheLimitReplacesTheUncertainSaveMessage() {
        Fixture f;
        f.load();
        f.notes.edit("b");
        f.notes.setDraft("Reviewed");
        f.notes.save();
        BridgeReply reply = BridgeReply::failure("Timed out", "unavailable");
        reply.uncertain = true;
        f.gateway.respond("saveDailyNote", reply);
        f.notes.setDraft(repeated(2001));
        f.notes.save();
        QCOMPARE(f.notes.saveError(), QStringLiteral("A note can have at most 2,000 characters."));
        QVERIFY(!f.notes.uncertain());
        f.notes.setDraft("Reviewed");
        QVERIFY(f.notes.saveError().isEmpty());
    }

    void aNewDraftClearsAnUncertainSave() {
        Fixture f;
        f.load();
        f.notes.edit("b");
        f.notes.setDraft("Reviewed");
        f.notes.save();
        BridgeReply reply = BridgeReply::failure("Timed out", "unavailable");
        reply.uncertain = true;
        f.gateway.respond("saveDailyNote", reply);
        f.notes.discard();
        QVERIFY(!f.notes.uncertain());
        f.notes.edit("c");
        QVERIFY(!f.notes.uncertain());
        QVERIFY(f.notes.saveError().isEmpty());
    }

    void discardDropsTheDraft() {
        Fixture f;
        f.load({note("a", "Moved")});
        f.notes.edit("a");
        f.notes.setDraft("Something else");
        f.notes.discard();
        QVERIFY(f.notes.editingTaskId().isEmpty());
        QCOMPARE(f.notes.row("a").value("note").toString(), QStringLiteral("Moved"));
        QCOMPARE(f.gateway.count("saveDailyNote"), 0);
    }

    // Counter

    void theCounterAppearsFrom1900Scalars() {
        Fixture f;
        f.notes.edit("a");
        f.notes.setDraft(repeated(1899));
        QVERIFY(!f.notes.counterVisible());
        f.notes.setDraft(repeated(1900));
        QVERIFY(f.notes.counterVisible());
        QCOMPARE(f.notes.counterText(), QStringLiteral("1,900 / 2,000"));
        f.notes.setDraft(repeated(1986));
        QCOMPARE(f.notes.counterText(), QStringLiteral("1,986 / 2,000"));
    }

    void theCounterCountsAnEmojiOnce() {
        Fixture f;
        f.notes.edit("a");
        const QString emoji = QString::fromUtf8("\xF0\x9F\x98\x80");
        // 1,000 emoji are 2,000 UTF-16 units but 1,000 scalars.
        QString text;
        for (int index = 0; index < 1000; ++index) {
            text += emoji;
        }
        f.notes.setDraft(text);
        QVERIFY(!f.notes.counterVisible());
        f.notes.setDraft(text + repeated(900));
        QCOMPARE(f.notes.counterText(), QStringLiteral("1,900 / 2,000"));
    }

    void aDraftOverTheLimitCannotBeSaved() {
        Fixture f;
        f.notes.edit("a");
        f.notes.setDraft(repeated(2000));
        QVERIFY(f.notes.canSave());
        f.notes.setDraft(repeated(2001));
        QVERIFY(!f.notes.canSave());
        f.notes.save();
        QCOMPARE(f.gateway.count("saveDailyNote"), 0);
        // Whitespace around the text doesn't count.
        f.notes.setDraft(QStringLiteral("  ") + repeated(2000) + QStringLiteral("\n"));
        QVERIFY(f.notes.canSave());
    }

    // Tab

    void advanceWithoutADraftEditsTheFirstOrLastRow() {
        Fixture f;
        f.notes.advance(1);
        QCOMPARE(f.notes.editingTaskId(), QStringLiteral("a"));
        f.notes.discard();
        f.notes.advance(-1);
        QCOMPARE(f.notes.editingTaskId(), QStringLiteral("d"));
    }

    void advanceMovesOnAndWrapsAround() {
        Fixture f;
        f.load();
        f.notes.edit("c");
        f.notes.advance(1);
        QCOMPARE(f.notes.editingTaskId(), QStringLiteral("d"));
        f.notes.advance(1);
        QCOMPARE(f.notes.editingTaskId(), QStringLiteral("a"));
        f.notes.advance(-1);
        QCOMPARE(f.notes.editingTaskId(), QStringLiteral("d"));
        QCOMPARE(f.gateway.count("saveDailyNote"), 0);
    }

    void advanceSavesAChangedDraftFirst() {
        Fixture f;
        f.load();
        f.notes.edit("a");
        f.notes.setDraft("Moved");
        f.notes.advance(1);
        QCOMPARE(f.notes.editingTaskId(), QStringLiteral("a"));
        QVERIFY(f.gateway.respond("saveDailyNote", savedReply("a", "Moved")));
        QCOMPARE(f.notes.editingTaskId(), QStringLiteral("b"));
        QCOMPARE(f.notes.row("a").value("note").toString(), QStringLiteral("Moved"));
    }

    void tabOnTheOnlyRowSavesTheDraft() {
        Fixture f;
        f.report({{"a", 3600 * second}});
        f.load();
        QSignalSpy saved(&f.notes, &DailyNotesStore::saved);
        f.notes.edit("a");
        f.notes.setDraft("Moved");
        f.notes.advance(1);
        QCOMPARE(f.gateway.count("saveDailyNote"), 1);
        QVERIFY(f.gateway.respond("saveDailyNote", savedReply("a", "Moved")));
        QVERIFY(f.notes.editingTaskId().isEmpty());
        QCOMPARE(saved.count(), 1);
        f.notes.edit("a");
        f.notes.setDraft("Moved again");
        f.notes.advance(-1);
        QCOMPARE(f.gateway.count("saveDailyNote"), 2);
    }

    void aFailedSaveStaysOnTheRow() {
        Fixture f;
        f.load();
        f.notes.edit("a");
        f.notes.setDraft("Moved");
        f.notes.moveTo("c");
        f.gateway.respond("saveDailyNote", BridgeReply::failure("The note changed", "note_changed"));
        QCOMPARE(f.notes.editingTaskId(), QStringLiteral("a"));
        // A later save doesn't jump to the row asked for before.
        f.notes.reloadAfterConflict();
        f.gateway.respond("dailyNotes", notesReply({}));
        f.notes.setDraft("Moved again");
        f.notes.save();
        f.gateway.respond("saveDailyNote", savedReply("a", "Moved again"));
        QVERIFY(f.notes.editingTaskId().isEmpty());
    }

    void aMoveOverTheLimitSaysWhyAndForgetsTheRow() {
        Fixture f;
        f.load();
        f.notes.edit("a");
        f.notes.setDraft(repeated(2001));
        f.notes.moveTo("c");
        QCOMPARE(f.notes.editingTaskId(), QStringLiteral("a"));
        QCOMPARE(f.notes.saveError(), QStringLiteral("A note can have at most 2,000 characters."));
        QCOMPARE(f.gateway.count("saveDailyNote"), 0);
        // The next save doesn't jump to the row asked for before.
        f.notes.setDraft("Moved");
        f.notes.save();
        QVERIFY(f.gateway.respond("saveDailyNote", savedReply("a", "Moved")));
        QVERIFY(f.notes.editingTaskId().isEmpty());
    }

    void advanceWithoutRowsDoesNothing() {
        Fixture f;
        f.report({});
        f.notes.advance(1);
        QVERIFY(f.notes.editingTaskId().isEmpty());
    }

    // Midnight

    void aDraftKeepsItsDateOverMidnight() {
        Fixture f;
        f.test.advanceTo("2026-11-10T22:50:00.000Z");
        f.load({note("a", "Moved")});
        f.notes.edit("b");
        f.notes.setDraft("Reviewed late");
        // 23:00 UTC is midnight in the test zone.
        f.test.advanceTo("2026-11-10T23:05:00.000Z");
        QCOMPARE(f.notes.date(), QStringLiteral("2026-11-10"));
        QCOMPARE(f.notes.rowIds(), QStringList({"a", "b", "c", "d"}));
        QCOMPARE(f.notes.row("a").value("note").toString(), QStringLiteral("Moved"));
        f.notes.save();
        QCOMPARE(f.gateway.lastArgs("saveDailyNote").at(1), QStringLiteral("2026-11-10"));
        QVERIFY(f.gateway.respond("saveDailyNote", savedReply("b", "Reviewed late")));
        // The reload after the save moves the page to the new day.
        QCOMPARE(f.notes.date(), QStringLiteral("2026-11-11"));
        QCOMPARE(f.gateway.lastArgs("dailyNotes"), QStringList({"2026-11-11"}));
        QVERIFY(f.notes.rowIds().isEmpty());
        QVERIFY(!f.notes.known());
    }

    void tabAfterMidnightMovesToTheNewDayInsteadOfTheNextRow() {
        Fixture f;
        f.test.advanceTo("2026-11-10T22:50:00.000Z");
        f.load();
        f.notes.edit("a");
        f.notes.setDraft("Moved late");
        f.test.advanceTo("2026-11-10T23:05:00.000Z");
        f.notes.advance(1);
        QVERIFY(f.gateway.respond("saveDailyNote", savedReply("a", "Moved late")));
        QVERIFY(f.notes.editingTaskId().isEmpty());
        QCOMPARE(f.notes.date(), QStringLiteral("2026-11-11"));
        QCOMPARE(f.gateway.lastArgs("dailyNotes"), QStringList({"2026-11-11"}));
    }

    void anotherRowAfterMidnightStartsNoDraftOnThePreviousDay() {
        Fixture f;
        f.test.advanceTo("2026-11-10T22:50:00.000Z");
        f.load();
        f.notes.edit("a");
        f.test.advanceTo("2026-11-10T23:05:00.000Z");
        f.notes.moveTo("b");
        QVERIFY(f.notes.editingTaskId().isEmpty());
        QCOMPARE(f.notes.date(), QStringLiteral("2026-11-11"));
        QCOMPARE(f.gateway.lastArgs("dailyNotes"), QStringList({"2026-11-11"}));
        QCOMPARE(f.gateway.count("saveDailyNote"), 0);
    }

    void editAfterMidnightEndsTheDraftAndReportsNoEdit() {
        Fixture f;
        f.test.advanceTo("2026-11-10T22:50:00.000Z");
        f.load();
        f.notes.edit("a");
        f.test.advanceTo("2026-11-10T23:05:00.000Z");
        // The rows still show the previous day until the read ends.
        QVERIFY(!f.notes.edit("b"));
        QVERIFY(f.notes.editingTaskId().isEmpty());
        QCOMPARE(f.notes.date(), QStringLiteral("2026-11-11"));
    }

    void discardingADraftAfterMidnightMovesToTheNewDay() {
        Fixture f;
        f.test.advanceTo("2026-11-10T22:50:00.000Z");
        f.load();
        f.notes.edit("b");
        f.test.advanceTo("2026-11-10T23:05:00.000Z");
        f.notes.discard();
        QCOMPARE(f.notes.date(), QStringLiteral("2026-11-11"));
        QCOMPARE(f.gateway.lastArgs("dailyNotes"), QStringList({"2026-11-11"}));
    }

    void withoutADraftMidnightMovesToTheNewDayAndReads() {
        Fixture f;
        f.load({note("a", "Moved")});
        f.test.advanceTo("2026-11-10T23:05:00.000Z");
        QCOMPARE(f.notes.date(), QStringLiteral("2026-11-11"));
        QCOMPARE(f.gateway.lastArgs("dailyNotes"), QStringList({"2026-11-11"}));
        QVERIFY(f.notes.rowIds().isEmpty());
        QCOMPARE(f.notes.doneCount(), 0);
    }

    void yesterdaysLateAnswerIsDropped() {
        Fixture f;
        f.notes.reload();
        f.test.advanceTo("2026-11-10T23:05:00.000Z");
        QVERIFY(f.gateway.respond("dailyNotes", notesReply({note("a", "Yesterday")})));
        QVERIFY(!f.notes.known());
        QCOMPARE(f.gateway.lastArgs("dailyNotes"), QStringList({"2026-11-11"}));
    }

    // Copy

    void copyDayCopiesEveryRowAndCountsMissingNotes() {
        Fixture f;
        f.load({note("a", "Moved endpoints\nFixed rounding"), note("c", "Planned")});
        f.notes.copyDay();
        QCOMPARE(f.copied, QStringList({"Billing\t3h 15m\t\"Moved endpoints\nFixed rounding\"\n"
                                        "Code review\t1h 30m\t\n"
                                        "Sprint planning\t45m\tPlanned\n"
                                        "Legacy cleanup\t30m\t"}));
        QCOMPARE(f.notes.message(),
                 QStringLiteral("Copied 4 rows, 2 without a note. Paste into a spreadsheet with a cell selected."));
        QVERIFY(!f.notes.messageIsHint());
    }

    void copyDayWithEveryNoteLeavesOutTheMissingPart() {
        Fixture f;
        f.report({{"a", 3600 * second}});
        f.load({note("a", "Moved")});
        f.notes.copyDay();
        QCOMPARE(f.notes.message(), QStringLiteral("Copied 1 row. Paste into a spreadsheet with a cell selected."));
    }

    void copyDayWithoutRowsCopiesNothing() {
        Fixture f;
        f.report({});
        f.notes.copyDay();
        QVERIFY(f.copied.isEmpty());
        QVERIFY(f.notes.message().isEmpty());
    }

    void theRunningTaskCopiesItsDurationAtCopyTime() {
        Fixture f;
        f.load();
        f.tracking.accept(WorklogItem::fromJson(worklogJson("w1", "c", "2026-11-10T11:00:00.000Z")));
        // No tick: the copy still counts the time since the last one.
        f.test.set("2026-11-10T12:30:00.000Z");
        QVERIFY(f.notes.copyRow("c"));
        QCOMPARE(f.copied.last(), QStringLiteral("Sprint planning\t1h 15m\t"));
    }

    void copyRowCopiesOneTask() {
        Fixture f;
        f.load({note("b", "Reviewed")});
        QVERIFY(f.notes.copyRow("b"));
        QCOMPARE(f.copied, QStringList({"Code review\t1h 30m\tReviewed"}));
        QCOMPARE(f.notes.message(), QStringLiteral("Copied Code review."));
    }

    void copyBeforeTheNotesAreReadGivesAHint() {
        Fixture f;
        f.notes.reload();
        QVERIFY(f.gateway.respond("dailyNotes", BridgeReply::failure("Server unreachable")));
        f.notes.copyDay();
        QVERIFY(!f.notes.copyRow("b"));
        QVERIFY(f.copied.isEmpty());
        QVERIFY(f.notes.messageIsHint());
        QVERIFY(f.notes.message().contains(QStringLiteral("aren't read yet")));
        f.load({note("b", "Reviewed")});
        QVERIFY(f.notes.copyRow("b"));
        QCOMPARE(f.copied, QStringList({"Code review\t1h 30m\tReviewed"}));
    }

    void saveAndCopyOfAnUnchangedDraftBeforeTheNotesAreReadGivesAHint() {
        Fixture f;
        f.notes.reload();
        QVERIFY(f.gateway.respond("dailyNotes", BridgeReply::failure("Server unreachable")));
        f.notes.edit("b");
        f.notes.saveAndCopy();
        QVERIFY(f.copied.isEmpty());
        QVERIFY(f.notes.messageIsHint());
        QVERIFY(f.notes.message().contains(QStringLiteral("aren't read yet")));
        QCOMPARE(f.notes.editingTaskId(), QStringLiteral("b"));
        QCOMPARE(f.gateway.count("saveDailyNote"), 0);
    }

    void saveAndCopyBeforeTheNotesAreReadCopiesTheSavedRow() {
        Fixture f;
        f.notes.edit("b");
        f.notes.setDraft("Reviewed");
        f.notes.saveAndCopy();
        f.gateway.respond("saveDailyNote", savedReply("b", "Reviewed"));
        QCOMPARE(f.copied, QStringList({"Code review\t1h 30m\tReviewed"}));
    }

    void copyRowWithoutTimeGivesAHint() {
        Fixture f;
        QVERIFY(!f.notes.copyRow("e"));
        QVERIFY(f.copied.isEmpty());
        QVERIFY(f.notes.messageIsHint());
        QCOMPARE(f.notes.message(), QStringLiteral("Only tasks with time today take a note."));
    }

    void saveAndCopyCopiesTheSavedRow() {
        Fixture f;
        f.load();
        f.notes.edit("b");
        f.notes.setDraft("Reviewed\nLeft comments");
        f.notes.saveAndCopy();
        QVERIFY(f.copied.isEmpty());
        f.gateway.respond("saveDailyNote", savedReply("b", "Reviewed\nLeft comments"));
        QCOMPARE(f.copied, QStringList({"Code review\t1h 30m\t\"Reviewed\nLeft comments\""}));
    }

    void saveAndCopyOverTheLimitSaysWhyAndForgetsTheCopy() {
        Fixture f;
        f.load();
        f.notes.edit("b");
        f.notes.setDraft(repeated(2001));
        f.notes.saveAndCopy();
        QCOMPARE(f.notes.saveError(), QStringLiteral("A note can have at most 2,000 characters."));
        QCOMPARE(f.gateway.count("saveDailyNote"), 0);
        f.notes.setDraft("Reviewed");
        f.notes.save();
        QVERIFY(f.gateway.respond("saveDailyNote", savedReply("b", "Reviewed")));
        QVERIFY(f.copied.isEmpty());
    }

    void saveAndCopyDuringASaveCopiesNothing() {
        Fixture f;
        f.load();
        f.notes.edit("b");
        f.notes.setDraft("Reviewed");
        f.notes.save();
        f.notes.saveAndCopy();
        QCOMPARE(f.gateway.count("saveDailyNote"), 1);
        QVERIFY(f.gateway.respond("saveDailyNote", savedReply("b", "Reviewed")));
        QVERIFY(f.copied.isEmpty());
    }

    void saveAndCopyOfAnUnchangedNoteCopiesAtOnce() {
        Fixture f;
        f.load({note("b", "Reviewed")});
        f.notes.edit("b");
        f.notes.saveAndCopy();
        QCOMPARE(f.copied, QStringList({"Code review\t1h 30m\tReviewed"}));
    }

    void theDraftPreviewShowsTheCopiedRow() {
        Fixture f;
        QVERIFY(f.notes.draftPreview().isEmpty());
        f.notes.edit("b");
        f.notes.setDraft("Reviewed\nLeft comments");
        QCOMPARE(f.notes.draftPreview(), QStringLiteral("Code review ⇥ 1h 30m ⇥ \"Reviewed\nLeft comments\""));
    }

    void theMessageClearsItself() {
        Fixture f;
        QSignalSpy changed(&f.notes, &DailyNotesStore::messageChanged);
        f.notes.hintNoTime();
        QVERIFY(!f.notes.message().isEmpty());
        QTRY_VERIFY_WITH_TIMEOUT(f.notes.message().isEmpty(), 7000);
        QCOMPARE(changed.count(), 2);
        f.notes.clearMessage();
        QCOMPARE(changed.count(), 2);
    }
};

REGISTER_TEST(DailyNotesStoreTests)
#include "DailyNotesStoreTests.moc"
