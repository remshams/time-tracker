#pragma once

#include <QObject>
#include <optional>

#include "Contracts/BridgeReply.h"
#include "Contracts/Models.h"
// The destination property needs the complete type.
#include "Features/WorklogMove/WorklogDestinationSearch.h"

class DisplayClock;
class TrackerGateway;
class WorklogHistoryStore;

// The state behind the "Move to task" dialog: the worklog, a destination search and the
// move itself. The move waits until the search results belong to the current query.
class WorklogMoveStore : public QObject {
    Q_OBJECT
    Q_PROPERTY(QString sourceTaskId READ sourceTaskId NOTIFY begun)
    // "13:00 to 13:45", with the days for a worklog across midnight, or "... to now" while it runs.
    Q_PROPERTY(QString rangeLabel READ rangeLabel NOTIFY begun)
    Q_PROPERTY(WorklogDestinationSearch *destination READ destination CONSTANT)
    Q_PROPERTY(bool canMove READ canMove NOTIFY canMoveChanged)
    Q_PROPERTY(bool pending READ pending NOTIFY pendingChanged)
    Q_PROPERTY(QString error READ error NOTIFY errorChanged)
public:
    WorklogMoveStore(TrackerGateway *gateway, WorklogHistoryStore *history, DisplayClock *clock,
                     QObject *parent = nullptr);

    QString sourceTaskId() const { return original_ ? original_->taskId : QString(); }
    QString rangeLabel() const;
    WorklogDestinationSearch *destination() const { return destination_; }
    bool canMove() const;
    bool pending() const { return pending_; }
    QString error() const { return error_; }

    // Captures the worklog from the shown history and starts the destination search for an
    // empty query. False when the worklog is not there any more.
    Q_INVOKABLE bool begin(const QString &worklogId);
    // Drops the dialog's state. An answer to a move that is still open only triggers the refresh.
    Q_INVOKABLE void cancel();
    Q_INVOKABLE void move();

signals:
    void begun();
    void canMoveChanged();
    void pendingChanged();
    void errorChanged();
    // The move worked; the dialog closes.
    void moved(const QString &destinationTaskId);
    // A write finished, successfully or not; the history, the tasks and the totals must reload.
    void refreshRequested();

private:
    void refreshCanMove();
    void setPending(bool pending);
    void setError(const QString &error);
    void finish(const BridgeReply &reply);

    TrackerGateway *gateway_;
    WorklogHistoryStore *history_;
    DisplayClock *clock_;
    std::optional<WorklogItem> original_;
    WorklogDestinationSearch *destination_;
    bool canMove_ = false;
    bool pending_ = false;
    QString error_;
    // Each dialog and each cancel takes a new session; answers for an older move are dropped.
    int session_ = 0;
};
