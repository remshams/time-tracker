#include "App/TrackerSync.h"

#include "Contracts/Models.h"
#include "Contracts/TrackerGateway.h"
#include "Features/Connection/ConnectionStore.h"
#include "Features/DailyTotals/DailyTotalsStore.h"
#include "Features/TaskCatalog/TaskCatalogStore.h"
#include "Features/Tracking/TrackingStore.h"
#include "Features/WorklogHistory/WorklogHistoryStore.h"
#include "Shared/DisplayClock.h"

TrackerSync::TrackerSync(TrackerGateway *gateway, DisplayClock *clock, Stores stores, int pollMilliseconds,
                         QObject *parent)
    : QObject(parent), gateway_(gateway), clock_(clock), stores_(stores) {
    pollTimer_.setInterval(pollMilliseconds);
    connect(&pollTimer_, &QTimer::timeout, this, &TrackerSync::poll);
    connect(clock_, &DisplayClock::dayChanged, this, &TrackerSync::restart);
    connect(stores_.tracking, &TrackingStore::refreshRequested, this, [this] { refresh(true); });
    connect(stores_.connection, &ConnectionStore::connected, this, [this] {
        // A new data source shares nothing with the previous one.
        stores_.catalog->reset();
        stores_.tracking->reset();
        stores_.totals->reset();
        stores_.history->clear();
        restart();
    });
}

void TrackerSync::restart() {
    overview_.reset();
    // The read that starts now comes after every write that asked for one.
    again_ = false;
    againReloadsHistory_ = false;
    refresh(true);
}

void TrackerSync::start() {
    pollTimer_.start();
    stores_.connection->connectSaved();
}

void TrackerSync::poll() {
    // Without a working connection, try to open it again instead of reading.
    // A connection change from Settings is on its way; reopening the old target now could
    // land after it and switch the data source back.
    if (stores_.connection->draftPending()) {
        return;
    }
    if (stores_.connection->status() == QStringLiteral("unavailable") && !stores_.tracking->known()) {
        stores_.connection->connectSaved();
        return;
    }
    // The first connection is still opening; a read now could only fail.
    if (stores_.connection->status() == QStringLiteral("connecting")) {
        return;
    }
    refresh(false);
}

void TrackerSync::refresh(bool reloadHistory) {
    if (overview_.pending()) {
        again_ = true;
        againReloadsHistory_ = againReloadsHistory_ || reloadHistory;
        return;
    }
    gateway_->refreshOverview(
        clock_->dayStart(), clock_->dayEnd(), clock_->now(),
        overview_.start([this, reloadHistory](const BridgeReply &reply) { apply(reply, reloadHistory); }));
}

QString TrackerSync::historySignature() const {
    const std::optional<TaskItem> selected = stores_.catalog->task(stores_.catalog->selectedTaskId());
    const std::optional<WorklogItem> &running = stores_.tracking->runningWorklog();
    QString signature = selected && selected->latestStart ? Timestamps::format(*selected->latestStart) : QString();
    if (running) {
        signature += QLatin1Char('|') + running->id + QLatin1Char('|') + running->taskId;
    }
    return signature;
}

void TrackerSync::apply(const BridgeReply &reply, bool reloadHistory) {
    if (reply.ok) {
        const Overview overview = Overview::fromJson(reply.data);
        const QString selectedBefore = stores_.catalog->selectedTaskId();
        const QString historyBefore = historySignature();
        if (overview.tasks) {
            stores_.catalog->accept(*overview.tasks);
        }
        if (overview.trackingKnown) {
            stores_.tracking->accept(overview.running);
        }
        stores_.totals->accept(overview.report);
        stores_.tracking->setStale(false);
        stores_.connection->markReachable();
        // A changed selection loads its own history. Otherwise the history reloads after a
        // write, when another client started, stopped or moved work on the selected task, or
        // when its last load failed, for example during an outage that has now ended.
        const bool historyChanged = historySignature() != historyBefore;
        const bool historyFailed = !stores_.history->error().isEmpty();
        if ((reloadHistory || historyChanged || historyFailed) && stores_.catalog->selectedTaskId() == selectedBefore) {
            stores_.history->reload();
        }
    } else {
        stores_.tracking->setStale(true);
        // The shown totals are now the last confirmed ones.
        stores_.totals->accept(std::nullopt);
        stores_.connection->markUnavailable(reply.error);
    }
    if (again_) {
        const bool history = againReloadsHistory_;
        again_ = false;
        againReloadsHistory_ = false;
        refresh(history);
    }
}
