#pragma once

#include <QObject>
#include <QTimer>

#include "Contracts/BridgeReply.h"
#include "Shared/LatestRequest.h"

class ConnectionStore;
class DailyTotalsStore;
class DisplayClock;
class TaskCatalogStore;
class TrackerGateway;
class TrackingStore;
class WorklogHistoryStore;

// Decides when the app reads: after connecting, after every write, at midnight and on a
// 30-second poll so changes from other clients show up. One read runs at a time; a
// request during a read runs once more when it ends. A new connection or a new day drops
// the read on its way, because it answers for the old source or the old day.
class TrackerSync : public QObject {
    Q_OBJECT
public:
    struct Stores {
        ConnectionStore *connection;
        TaskCatalogStore *catalog;
        TrackingStore *tracking;
        DailyTotalsStore *totals;
        WorklogHistoryStore *history;
    };

    TrackerSync(TrackerGateway *gateway, DisplayClock *clock, Stores stores, int pollMilliseconds = 30000,
                QObject *parent = nullptr);

    // Opens the saved connection and starts polling.
    void start();
    // Reads the overview. `reloadHistory` also reloads the selected task's history, which
    // every write needs.
    Q_INVOKABLE void refresh(bool reloadHistory = false);

private:
    void poll();
    // Drops the read on its way and reads again, with the selected task's history.
    void restart();
    void apply(const BridgeReply &reply, bool reloadHistory);
    // What the selected task's history depends on: its latest start and the running worklog.
    QString historySignature() const;

    TrackerGateway *gateway_;
    DisplayClock *clock_;
    Stores stores_;
    QTimer pollTimer_;
    LatestRequest<BridgeReply> overview_;
    bool again_ = false;
    bool againReloadsHistory_ = false;
};
