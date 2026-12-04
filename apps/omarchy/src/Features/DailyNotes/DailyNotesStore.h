#pragma once

#include <QDate>
#include <QHash>
#include <QObject>
#include <QStringList>
#include <QTimer>
#include <QVariantMap>
#include <functional>
#include <optional>

#include "Contracts/BridgeReply.h"

class DailyTotalsStore;
class DisplayClock;
class TaskCatalogStore;
class TrackerGateway;
class TrackingStore;

// Today's notes: one note per task with time today (ADR 0047). Holds the notes of the shown
// date, one draft at a time, and the copy for a spreadsheet.
//
// A draft keeps the shown date: the date moves only while no draft is open. When the day rolls
// over during a draft, the page stays on that date until the draft is saved or discarded, then
// moves to the new day on the next reload.
class DailyNotesStore : public QObject {
    Q_OBJECT
    // The notes of the shown date were read at least once.
    Q_PROPERTY(bool known READ known NOTIFY notesChanged)
    // Why the last read failed. The page shows it and keeps the notes it had.
    Q_PROPERTY(QString loadError READ loadError NOTIFY notesChanged)
    // The rows' task IDs in their order. Changes only when tasks come, go or swap places, so a
    // view built on it keeps its rows, and the editor its focus, while durations tick.
    Q_PROPERTY(QStringList rowIds READ rowIds NOTIFY rowIdsChanged)
    // Counts every change of the rows' values; bindings read it to re-run.
    Q_PROPERTY(int revision READ revision NOTIFY rowsChanged)
    Q_PROPERTY(int doneCount READ doneCount NOTIFY rowsChanged)
    Q_PROPERTY(int totalCount READ totalCount NOTIFY rowsChanged)
    Q_PROPERTY(QString subtitle READ subtitle NOTIFY rowsChanged)
    Q_PROPERTY(QString editingTaskId READ editingTaskId NOTIFY draftChanged)
    Q_PROPERTY(QString draft READ draft WRITE setDraft NOTIFY draftChanged)
    Q_PROPERTY(bool saving READ saving NOTIFY draftChanged)
    // The last save found a note other than the one the user saw.
    Q_PROPERTY(bool conflict READ conflict NOTIFY draftChanged)
    // The last save failed in a way that may have stored the note anyway.
    Q_PROPERTY(bool uncertain READ uncertain NOTIFY draftChanged)
    Q_PROPERTY(QString saveError READ saveError NOTIFY draftChanged)
    Q_PROPERTY(bool counterVisible READ counterVisible NOTIFY draftChanged)
    Q_PROPERTY(QString counterText READ counterText NOTIFY draftChanged)
    Q_PROPERTY(bool canSave READ canSave NOTIFY draftChanged)
    // A short confirmation after a copy, or a hint why a key did nothing. It clears itself.
    Q_PROPERTY(QString message READ message NOTIFY messageChanged)
    Q_PROPERTY(bool messageIsHint READ messageIsHint NOTIFY messageChanged)
public:
    using Clipboard = std::function<void(const QString &)>;

    DailyNotesStore(TrackerGateway *gateway, TaskCatalogStore *catalog, TrackingStore *tracking,
                    DailyTotalsStore *totals, DisplayClock *clock, Clipboard clipboard, QObject *parent = nullptr);

    // The shown date as "2026-12-03".
    QString date() const;
    bool known() const { return known_; }
    QString loadError() const { return loadError_; }
    QStringList rowIds() const { return rowIds_; }
    int revision() const { return revision_; }
    int doneCount() const;
    int totalCount() const { return static_cast<int>(rowIds_.size()); }
    QString subtitle() const;
    QString editingTaskId() const { return editingTaskId_; }
    QString draft() const { return draft_; }
    void setDraft(const QString &draft);
    bool saving() const { return saving_; }
    bool conflict() const { return conflict_; }
    bool uncertain() const { return uncertain_; }
    QString saveError() const { return saveError_; }
    bool counterVisible() const;
    QString counterText() const;
    bool canSave() const;
    QString message() const { return message_; }
    bool messageIsHint() const { return messageIsHint_; }

    // One row for QML: {taskId, name, colorName, archived, running, seconds, duration, note}.
    Q_INVOKABLE QVariantMap row(const QString &taskId) const;
    // The task has time on the shown date, so it can have a note there.
    bool hasTime(const QString &taskId) const;
    // What the draft copies as, with the tabs shown as arrows.
    Q_INVOKABLE QString draftPreview() const;

    // Reads the notes of the shown date. A read already running runs once more when it ends.
    Q_INVOKABLE void reload();
    // Forgets everything from the previous data source.
    void reset();

    // Starts a draft for the task with its stored note, or continues the task's open draft.
    // Another task's changed draft is saved first, as with moveTo(), and stays open when that
    // save fails. False when the task has no time on the shown date, a save is running, or an
    // unchanged draft held over midnight ended instead.
    Q_INVOKABLE bool edit(const QString &taskId);
    // Saves the draft, then edits the next (`step` 1) or previous (-1) row. Without a draft it
    // edits the first or last row. With a single row it only saves.
    Q_INVOKABLE void advance(int step);
    // Saves the draft, then edits `taskId`. An unchanged draft just ends. After midnight no new
    // draft starts on the previous day.
    Q_INVOKABLE void moveTo(const QString &taskId);
    // Sends the draft with the note the user saw as the expected one. The same text again
    // only closes the draft. A draft over the limit gets a save error instead.
    Q_INVOKABLE void save();
    // Saves, then copies the task's row.
    Q_INVOKABLE void saveAndCopy();
    Q_INVOKABLE void discard();
    // The notes page closes: an unchanged draft ends and a changed one is saved. A draft that
    // fails to save stays open, and the page shows it when it opens again.
    Q_INVOKABLE void leave();
    // After a conflict: reads the notes and puts the stored note into the draft, unless the user
    // edited the draft or moved to another one before the read ended. After an unconfirmed
    // save: reads the notes and expects the stored note on the next save, keeping the draft.
    Q_INVOKABLE void reloadAfterConflict();

    // Copies every row. Before the notes were read it copies nothing and gives a hint.
    Q_INVOKABLE void copyDay();
    // Copies one task's row. False, with a hint, when the task has no time on the shown date or
    // the notes weren't read yet.
    Q_INVOKABLE bool copyRow(const QString &taskId);
    // Shows the hint that only tasks with time today take a note.
    Q_INVOKABLE void hintNoTime();
    // Shows why edit() returned false: a save is running, or the task has no time today.
    Q_INVOKABLE void hintWhyNoEdit();
    Q_INVOKABLE void clearMessage();

signals:
    void notesChanged();
    void rowIdsChanged();
    void rowsChanged();
    void draftChanged();
    void messageChanged();
    // A draft was stored or turned out unchanged, and no other draft follows; the dialog closes.
    void saved();
    // A save ended, stored or not. An edit() that had to save another draft first has its draft
    // open now, or the other draft stays open with its error.
    void saveFinished();

private:
    // The draft a reload after a conflict or an unconfirmed save was asked for, and its text then.
    struct DraftReload {
        QString taskId;
        QString draft;
    };

    struct Row {
        QString taskId;
        QString name;
        bool archived = false;
        qint64 seconds = 0;
        QString note;
    };

    QDate today() const;
    QList<Row> rowsNow() const;
    std::optional<Row> rowFor(const QString &taskId) const;
    void takeTotals();
    void refreshRows();
    void catchUpDay();
    // Shows today's date with nothing read yet.
    void startToday();
    void beginDraft(const QString &taskId);
    void endDraft();
    void finishRead(int generation, const QDate &date, const BridgeReply &reply);
    // Starts a save that edits `nextTaskId` or copies the row once it succeeds.
    void saveThen(const QString &nextTaskId, bool copy);
    void finishSave(int generation, const BridgeReply &reply);
    void takeSaveReply(const BridgeReply &reply);
    // Closes the draft after it was stored or found unchanged, then runs what was waiting for
    // the save.
    void afterSave();
    // Takes the stored note of the shown date into the draft that asked for a reload.
    void takeReloadedNote(const DraftReload &request);
    // Copies the row without checking that the notes were read.
    bool copyRowNow(const QString &taskId);
    // Hints that a copy waits for the notes. True when they weren't read yet.
    bool hintUnreadNotes();
    void showMessage(const QString &text, bool hint);
    // The draft differs from the note the user saw.
    bool edited() const;
    int draftLength() const;

    TrackerGateway *gateway_;
    TaskCatalogStore *catalog_;
    TrackingStore *tracking_;
    DailyTotalsStore *totals_;
    DisplayClock *clock_;
    Clipboard clipboard_;

    // Counts data sources, so an answer from the previous one is dropped.
    int generation_ = 0;
    QDate date_;
    QHash<QString, QString> notes_;
    bool known_ = false;
    QString loadError_;
    bool reading_ = false;
    bool readAgain_ = false;
    // The draft that asked for a reload after a conflict or an unconfirmed save.
    std::optional<DraftReload> draftReload_;

    // Today's seconds per task, taken from the totals while they cover the shown date.
    QHash<QString, qint64> seconds_;
    bool totalsKnown_ = false;
    QStringList rowIds_;
    int revision_ = 0;

    QString editingTaskId_;
    QString reviewedText_;
    // The text of the last save request, which an unconfirmed save may have stored.
    QString sentText_;
    QString draft_;
    bool saving_ = false;
    bool conflict_ = false;
    bool uncertain_ = false;
    QString saveError_;
    // What follows a successful save: the task to edit next, and whether to copy the row.
    QString nextTaskId_;
    bool copyAfterSave_ = false;

    QString message_;
    bool messageIsHint_ = false;
    QTimer messageTimer_;
};
