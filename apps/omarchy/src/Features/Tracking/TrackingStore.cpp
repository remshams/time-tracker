#include "Features/Tracking/TrackingStore.h"

#include <QPointer>

#include "Contracts/TrackerGateway.h"
#include "Shared/DisplayClock.h"
#include "Shared/Format.h"

namespace {
// How long a tracking error stays at least.
constexpr qint64 errorSeconds = 10;
} // namespace

TrackingStore::TrackingStore(TrackerGateway *gateway, DisplayClock *clock, QObject *parent)
    : QObject(parent), gateway_(gateway), clock_(clock) {
    connect(this, &TrackingStore::stateChanged, this, &TrackingStore::runningSinceLabelChanged);
    // A timer from today becomes yesterday's at midnight.
    connect(clock_, &DisplayClock::dayChanged, this, &TrackingStore::runningSinceLabelChanged);
    connect(clock_, &DisplayClock::ticked, this, [this] {
        if (running_) {
            emit elapsedChanged();
        }
        // An error stays long enough to read and goes once a read showed the reloaded state.
        if (!error_.isEmpty() && reloadedSinceError_ && errorSince_.secsTo(clock_->now()) >= errorSeconds) {
            setError(QString());
        }
    });
}

void TrackingStore::accept(const std::optional<WorklogItem> &running) {
    const bool wasAvailable = available();
    const bool changed =
        !known_ || running_.has_value() != running.has_value() ||
        (running_ && running &&
         (running_->id != running->id || running_->start != running->start || running_->taskId != running->taskId));
    known_ = true;
    running_ = running;
    reloadedSinceError_ = true;
    if (changed) {
        emit stateChanged();
        emit elapsedChanged();
    }
    if (wasAvailable != available()) {
        emit availabilityChanged();
    }
}

void TrackingStore::setStale(bool stale) {
    if (stale_ == stale) {
        return;
    }
    stale_ = stale;
    emit staleChanged();
    emit noticeChanged();
}

QString TrackingStore::notice() const {
    if (!error_.isEmpty()) {
        return error_;
    }
    return stale_ ? tr("Last confirmed state. The connection is unavailable.") : QString();
}

void TrackingStore::reset() {
    const bool wasAvailable = available();
    known_ = false;
    running_.reset();
    emit stateChanged();
    emit elapsedChanged();
    setError(QString());
    if (wasAvailable != available()) {
        emit availabilityChanged();
    }
}

QString TrackingStore::runningSinceLabel() const {
    return running_ ? Format::moment(running_->start, clock_->now().toLocalTime().date()) : QString();
}

qint64 TrackingStore::elapsedSeconds() const {
    return running_ ? qMax<qint64>(0, running_->start.secsTo(clock_->now())) : 0;
}

void TrackingStore::start(const QString &taskId) {
    if (!available() || taskId.isEmpty() || runningTaskId() == taskId) {
        return;
    }
    setError(QString());
    setPending(true);
    const QString expected = running_ ? running_->id : QString();
    QPointer<TrackingStore> self(this);
    gateway_->startTracking(taskId, expected, clock_->now(), [self](const BridgeReply &reply) {
        if (self) {
            self->finish(reply, tr("The tracking change could not be confirmed. Check the timer before trying again."));
        }
    });
}

void TrackingStore::stop() {
    if (!available() || !running_) {
        return;
    }
    // Read before the setters below, because their signals could change running_.
    const auto worklogId = running_->id;
    setError(QString());
    setPending(true);
    QPointer<TrackingStore> self(this);
    gateway_->stopTracking(worklogId, clock_->now(), [self](const BridgeReply &reply) {
        if (self) {
            self->finish(reply, tr("The stop could not be confirmed. Check the timer before trying again."));
        }
    });
}

void TrackingStore::toggle(const QString &taskId) {
    if (running_) {
        stop();
    } else {
        start(taskId);
    }
}

void TrackingStore::setPending(bool pending) {
    if (pending_ == pending) {
        return;
    }
    const bool wasAvailable = available();
    pending_ = pending;
    emit pendingChanged();
    if (wasAvailable != available()) {
        emit availabilityChanged();
    }
}

void TrackingStore::setError(const QString &error) {
    if (error_ == error) {
        return;
    }
    error_ = error;
    emit errorChanged();
    emit noticeChanged();
}

void TrackingStore::finish(const BridgeReply &reply, const QString &unconfirmed) {
    setPending(false);
    if (!reply.ok) {
        setError(reply.userMessage(unconfirmed));
        errorSince_ = clock_->now();
        reloadedSinceError_ = false;
    }
    emit refreshRequested();
}
