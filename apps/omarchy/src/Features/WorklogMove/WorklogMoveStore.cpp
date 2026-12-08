#include "Features/WorklogMove/WorklogMoveStore.h"

#include <QPointer>

#include "Contracts/TrackerGateway.h"
#include "Features/WorklogHistory/WorklogHistoryStore.h"
#include "Shared/DisplayClock.h"
#include "Shared/Format.h"

WorklogMoveStore::WorklogMoveStore(TrackerGateway *gateway, WorklogHistoryStore *history, DisplayClock *clock,
                                   QObject *parent)
    : QObject(parent), gateway_(gateway), history_(history), clock_(clock),
      destination_(new WorklogDestinationSearch(gateway, this)) {
    connect(destination_, &WorklogDestinationSearch::searchStateChanged, this, &WorklogMoveStore::refreshCanMove);
    connect(destination_, &WorklogDestinationSearch::selectionChanged, this, &WorklogMoveStore::refreshCanMove);
    // The user is working on the search now, so an old move error is out of date.
    connect(destination_, &WorklogDestinationSearch::queryChanged, this, [this] { setError(QString()); });
    // A failed search shows up in the dialog's one error line.
    connect(destination_, &WorklogDestinationSearch::errorChanged, this, [this] { setError(destination_->error()); });
}

QString WorklogMoveStore::rangeLabel() const {
    return original_ ? Format::range(original_->start, original_->end, clock_->now().toLocalTime().date()) : QString();
}

bool WorklogMoveStore::canMove() const {
    return destination_->fresh() && !pending_ && destination_->currentIndex() >= 0;
}

bool WorklogMoveStore::begin(const QString &worklogId) {
    const std::optional<WorklogItem> item = history_->worklog(worklogId);
    if (!item) {
        return false;
    }
    ++session_;
    original_ = item;
    setPending(false);
    setError(QString());
    emit begun();
    destination_->begin(item->taskId);
    return true;
}

void WorklogMoveStore::cancel() {
    ++session_;
    destination_->reset();
}

void WorklogMoveStore::move() {
    if (!canMove() || !original_) {
        return;
    }
    const WorklogItem original = *original_;
    const QString destination = destination_->selectedTaskId();
    setError(QString());
    setPending(true);
    const int session = session_;
    QPointer<WorklogMoveStore> self(this);
    gateway_->moveWorklog(original.id, original.taskId, original.startText, original.endText, destination,
                          [self, session, destination](const BridgeReply &reply) {
        if (!self) {
            return;
        }
        if (session == self->session_) {
            self->finish(reply);
            if (reply.ok) {
                emit self->moved(destination);
            }
        }
        emit self->refreshRequested();
    });
}

void WorklogMoveStore::refreshCanMove() {
    const bool next = canMove();
    if (next != canMove_) {
        canMove_ = next;
        emit canMoveChanged();
    }
}

void WorklogMoveStore::setPending(bool pending) {
    if (pending_ != pending) {
        pending_ = pending;
        emit pendingChanged();
        refreshCanMove();
    }
}

void WorklogMoveStore::setError(const QString &error) {
    if (error_ != error) {
        error_ = error;
        emit errorChanged();
    }
}

void WorklogMoveStore::finish(const BridgeReply &reply) {
    setPending(false);
    if (!reply.ok) {
        setError(
            reply.userMessage(tr("The move could not be confirmed. Check the reloaded history before moving again.")));
    }
}
