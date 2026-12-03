#pragma once

#include <QObject>
#include <QTimer>

struct BridgeReply;
class ConnectionStore;
class DailyNotesStore;
class DailyTotalsStore;
class DisplayClock;
class TaskCatalogStore;
class TrackerGateway;
class TrackingStore;
class WorklogHistoryStore;

// Decides when the app reads: after connecting, after every write, at midnight and on a
// 30-second poll so changes from other clients show up. One overview read runs at a time; a
// request during a read runs once more when it ends. Every successful overview read also
// starts a read of today's notes. That read runs on its own, so the next overview read can
// start while it still runs; DailyNotesStore keeps its own reads to one at a time.
class TrackerSync : public QObject {
    Q_OBJECT
public:
    struct Stores {
        ConnectionStore *connection;
        TaskCatalogStore *catalog;
        TrackingStore *tracking;
        DailyTotalsStore *totals;
        WorklogHistoryStore *history;
        DailyNotesStore *notes;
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
    void apply(const BridgeReply &reply, bool reloadHistory);
    // What the selected task's history depends on: its latest start and the running worklog.
    QString historySignature() const;

    TrackerGateway *gateway_;
    DisplayClock *clock_;
    Stores stores_;
    QTimer pollTimer_;
    bool inFlight_ = false;
    bool again_ = false;
    bool againReloadsHistory_ = false;
};
