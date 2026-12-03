#include "App/TrackerSync.h"

#include <QPointer>

#include "Contracts/Models.h"
#include "Contracts/TrackerGateway.h"
#include "Features/Connection/ConnectionStore.h"
#include "Features/DailyNotes/DailyNotesStore.h"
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
    connect(clock_, &DisplayClock::dayChanged, this, [this] { refresh(true); });
    connect(stores_.tracking, &TrackingStore::refreshRequested, this, [this] { refresh(true); });
    connect(stores_.connection, &ConnectionStore::connected, this, [this] {
        // A new data source shares nothing with the previous one.
        stores_.catalog->reset();
        stores_.tracking->reset();
        stores_.totals->reset();
        stores_.history->clear();
        stores_.notes->reset();
        refresh(true);
    });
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
    if (inFlight_) {
        again_ = true;
        againReloadsHistory_ = againReloadsHistory_ || reloadHistory;
        return;
    }
    inFlight_ = true;
    QPointer<TrackerSync> self(this);
    gateway_->refreshOverview(clock_->dayStart(), clock_->dayEnd(), clock_->now(),
                              [self, reloadHistory](const BridgeReply &reply) {
        if (self) {
            self->apply(reply, reloadHistory);
        }
    });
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
    inFlight_ = false;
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
        // write, or when another client started, stopped or moved work on the selected task.
        const bool historyChanged = historySignature() != historyBefore;
        if ((reloadHistory || historyChanged) && stores_.catalog->selectedTaskId() == selectedBefore) {
            stores_.history->reload();
        }
        // Notes have their own read, so a failed one never holds up the rest of the window.
        stores_.notes->reload();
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
