#pragma once

#include <QDateTime>
#include <QObject>
#include <QString>
#include <optional>

#include "Contracts/BridgeReply.h"
#include "Contracts/Models.h"
// The destination property needs the complete type.
#include "Features/WorklogMove/WorklogDestinationSearch.h"

class DisplayClock;
class TrackerGateway;
class WorklogHistoryStore;

// The draft behind the "Split worklog" dialog: the reviewed worklog, the split time as local
// text fields and, optionally, a half that moves to another task. The split time must lie
// strictly between the start and the end, or now for a running worklog. The store sends the
// original task and timestamps along, so the core can reject a stale split. The core owns
// the remaining rules, such as overlap on the destination.
class WorklogSplitStore : public QObject {
    Q_OBJECT
    Q_PROPERTY(QString sourceTaskId READ sourceTaskId NOTIFY begun)
    Q_PROPERTY(bool running READ running NOTIFY begun)
    Q_PROPERTY(QDateTime start READ start NOTIFY begun)
    // Invalid while the worklog runs.
    Q_PROPERTY(QDateTime end READ end NOTIFY begun)
    // Whether the worklog touches more than one local day, so the date is a field too.
    Q_PROPERTY(bool needsDate READ needsDate NOTIFY begun)
    Q_PROPERTY(QString timeZone READ timeZone NOTIFY begun)
    Q_PROPERTY(QString splitDate READ splitDate WRITE setSplitDate NOTIFY fieldsChanged)
    Q_PROPERTY(QString splitTime READ splitTime WRITE setSplitTime NOTIFY fieldsChanged)
    // Whether the split time can be read and lies inside the worklog. The preview below is
    // empty while it doesn't.
    Q_PROPERTY(bool valid READ valid NOTIFY previewChanged)
    Q_PROPERTY(QString validationMessage READ validationMessage NOTIFY previewChanged)
    Q_PROPERTY(QString earlierRange READ earlierRange NOTIFY previewChanged)
    Q_PROPERTY(QString laterRange READ laterRange NOTIFY previewChanged)
    Q_PROPERTY(qint64 earlierSeconds READ earlierSeconds NOTIFY previewChanged)
    Q_PROPERTY(qint64 laterSeconds READ laterSeconds NOTIFY previewChanged)
    // The task each half will belong to; empty for a moving half without a destination.
    Q_PROPERTY(QString earlierTaskId READ earlierTaskId NOTIFY previewChanged)
    Q_PROPERTY(QString laterTaskId READ laterTaskId NOTIFY previewChanged)
    Q_PROPERTY(bool moving READ moving WRITE setMoving NOTIFY moveChanged)
    // "earlier" or "later".
    Q_PROPERTY(QString movedHalf READ movedHalf WRITE setMovedHalf NOTIFY moveChanged)
    // The search for the moved half's task, the same one the move dialog uses. It runs only
    // while a half moves.
    Q_PROPERTY(WorklogDestinationSearch *destination READ destination CONSTANT)
    Q_PROPERTY(bool canSplit READ canSplit NOTIFY canSplitChanged)
    Q_PROPERTY(bool pending READ pending NOTIFY pendingChanged)
    Q_PROPERTY(QString error READ error NOTIFY errorChanged)
public:
    WorklogSplitStore(TrackerGateway *gateway, WorklogHistoryStore *history, DisplayClock *clock,
                      QObject *parent = nullptr);

    QString sourceTaskId() const { return original_ ? original_->taskId : QString(); }
    bool running() const { return original_ && original_->isRunning(); }
    QDateTime start() const { return original_ ? original_->start : QDateTime(); }
    QDateTime end() const { return original_ && original_->end ? *original_->end : QDateTime(); }
    bool needsDate() const { return needsDate_; }
    QString timeZone() const { return timeZone_; }
    QString splitDate() const { return date_; }
    QString splitTime() const { return time_; }
    void setSplitDate(const QString &text);
    void setSplitTime(const QString &text);
    // The instant the fields name, inside the worklog or not. Invalid while they can't be read.
    QDateTime splitAt() const;
    bool valid() const;
    QString validationMessage() const;
    // A time as the dialog shows it, with the date when the worklog spans more than one day.
    Q_INVOKABLE QString label(const QDateTime &value) const;
    QString earlierRange() const;
    QString laterRange() const;
    qint64 earlierSeconds() const;
    qint64 laterSeconds() const;
    QString earlierTaskId() const;
    QString laterTaskId() const;
    bool moving() const { return moving_; }
    void setMoving(bool moving);
    QString movedHalf() const { return movedHalf_; }
    void setMovedHalf(const QString &half);
    WorklogDestinationSearch *destination() const { return destination_; }
    bool canSplit() const;
    bool pending() const { return pending_; }
    QString error() const { return error_; }

    // Captures the worklog from the shown history and offers a split time: the middle of a
    // completed worklog, or the last full minute of a running one. False when the worklog is
    // not there any more.
    Q_INVOKABLE bool begin(const QString &worklogId);
    // Drops the draft. An answer to a split that is still open only triggers the refresh.
    Q_INVOKABLE void cancel();
    Q_INVOKABLE void split();

signals:
    // A new draft was captured.
    void begun();
    void fieldsChanged();
    void previewChanged();
    void moveChanged();
    void canSplitChanged();
    void pendingChanged();
    void errorChanged();
    // The split worked; the dialog closes.
    void splitCompleted();
    // A write finished, successfully or not; the history, the tasks and the totals must reload.
    void refreshRequested();

private:
    // Where the worklog ends now: its end, or the current time while it runs.
    QDateTime upperBound() const;
    // The split time while it lies strictly inside the worklog.
    std::optional<QDateTime> insideSplit() const;
    QString taskIdOfHalf(const QString &half) const;
    void fieldEdited(QString &field, const QString &text);
    void refreshPreview();
    void refreshCanSplit();
    void setPending(bool pending);
    void setError(const QString &error);
    void finish(const BridgeReply &reply);

    TrackerGateway *gateway_;
    WorklogHistoryStore *history_;
    DisplayClock *clock_;
    WorklogDestinationSearch *destination_;
    std::optional<WorklogItem> original_;
    // The offered split time and the texts that show it. Untouched fields send exactly this
    // instant, so a time in a repeated daylight-saving hour isn't read as the other one.
    QDateTime offered_;
    QString offeredDate_;
    QString offeredTime_;
    QString date_;
    QString time_;
    QString timeZone_;
    bool needsDate_ = false;
    bool moving_ = false;
    QString movedHalf_ = QStringLiteral("later");
    bool canSplit_ = false;
    bool pending_ = false;
    QString error_;
    // Each draft and each cancel takes a new session; answers for an older split are dropped.
    int session_ = 0;
    // Whether a draft is open. The preview of a running worklog only ticks while it is.
    bool active_ = false;
};
