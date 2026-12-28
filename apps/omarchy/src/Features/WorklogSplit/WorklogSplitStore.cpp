#include "Features/WorklogSplit/WorklogSplitStore.h"

#include <QPointer>
#include <algorithm>

#include "Contracts/TrackerGateway.h"
#include "Features/WorklogHistory/WorklogHistoryStore.h"
#include "Shared/DisplayClock.h"
#include "Shared/LocalFields.h"

namespace {

constexpr qint64 millisecondsPerMinute = 60000;

// The editor works in whole minutes. Time zone offsets are whole minutes too, so a whole
// minute since the epoch is a whole local minute.
QDateTime minuteNumber(qint64 minute) {
    return QDateTime::fromMSecsSinceEpoch(minute * millisecondsPerMinute).toUTC();
}

QDateTime firstMinuteAfter(const QDateTime &value) {
    return minuteNumber(value.toMSecsSinceEpoch() / millisecondsPerMinute + 1);
}

QDateTime lastMinuteBefore(const QDateTime &value) {
    return minuteNumber((value.toMSecsSinceEpoch() - 1) / millisecondsPerMinute);
}

// The split time the dialog starts with. It lies inside the worklog whenever a whole minute does.
QDateTime offeredSplit(const WorklogItem &worklog, const QDateTime &now) {
    // The current time rounded down. At an exact minute that is the one before, because the
    // split time must be earlier than now. A worklog that started less than a minute ago has
    // no such minute yet, so the offer is the first one after the start. It becomes valid
    // once the clock passes it.
    if (!worklog.end) {
        return std::max(lastMinuteBefore(now), firstMinuteAfter(worklog.start));
    }
    // The middle, rounded to the nearest minute.
    const qint64 start = worklog.start.toMSecsSinceEpoch();
    const qint64 middle = start + (worklog.end->toMSecsSinceEpoch() - start) / 2;
    return minuteNumber((middle + millisecondsPerMinute / 2) / millisecondsPerMinute);
}

} // namespace

WorklogSplitStore::WorklogSplitStore(TrackerGateway *gateway, WorklogHistoryStore *history, DisplayClock *clock,
                                     QObject *parent)
    : QObject(parent), gateway_(gateway), history_(history), clock_(clock),
      destination_(new WorklogDestinationSearch(gateway, this)) {
    connect(destination_, &WorklogDestinationSearch::searchStateChanged, this, &WorklogSplitStore::refreshCanSplit);
    connect(destination_, &WorklogDestinationSearch::selectionChanged, this, &WorklogSplitStore::refreshPreview);
    // The old message names the old draft, so every edit of the draft, including the choice of
    // the destination, drops it.
    connect(destination_, &WorklogDestinationSearch::queryChanged, this, [this] { setError(QString()); });
    connect(destination_, &WorklogDestinationSearch::selectionChanged, this, [this] {
        // A search answer selects its first match. That is no edit, and the refusal of a running
        // split may have arrived just before it.
        if (!destination_->searching()) {
            setError(QString());
        }
    });
    // A failed search only matters while a half moves, and then it shares the dialog's error line.
    connect(destination_, &WorklogDestinationSearch::errorChanged, this, [this] {
        if (moving_) {
            setError(destination_->error());
        }
    });
    connect(clock_, &DisplayClock::ticked, this, [this] {
        // A running worklog ends now, so its later half grows and a typed time can become valid.
        if (active_ && running()) {
            refreshPreview();
        }
    });
}

void WorklogSplitStore::setSplitDate(const QString &text) {
    fieldEdited(date_, text);
}

void WorklogSplitStore::setSplitTime(const QString &text) {
    fieldEdited(time_, text);
}

QDateTime WorklogSplitStore::splitAt() const {
    if (!original_) {
        return QDateTime();
    }
    if (date_.trimmed() == offeredDate_ && time_.trimmed() == offeredTime_) {
        return offered_;
    }
    const std::optional<QDateTime> typed = LocalFields::parse(date_.trimmed(), time_.trimmed());
    return typed ? typed->toUTC() : QDateTime();
}

QDateTime WorklogSplitStore::upperBound() const {
    return original_ && original_->end ? *original_->end : clock_->now();
}

std::optional<QDateTime> WorklogSplitStore::insideSplit() const {
    QDateTime at = splitAt();
    if (!original_ || !at.isValid() || at <= original_->start || at >= upperBound()) {
        return std::nullopt;
    }
    return at;
}

bool WorklogSplitStore::valid() const {
    return insideSplit().has_value();
}

QString WorklogSplitStore::label(const QDateTime &value) const {
    return needsDate_ ? LocalFields::date(value) + QLatin1Char(' ') + LocalFields::time(value)
                      : LocalFields::time(value);
}

QString WorklogSplitStore::validationMessage() const {
    if (!original_) {
        return QString();
    }
    const QDateTime first = firstMinuteAfter(original_->start);
    const QDateTime last = lastMinuteBefore(upperBound());
    if (first > last) {
        return original_->isRunning()
                   ? tr("No full minute lies between the start and now, so this worklog can't be split yet.")
                   : tr("No full minute lies between the start and the end, so this worklog can't be split.");
    }
    if (!splitAt().isValid()) {
        return needsDate_ ? tr("Enter the date as YYYY-MM-DD and the time as HH:MM, for example 2026-11-20 and 09:30.")
                          : tr("Enter the time as HH:MM, for example 09:30.");
    }
    if (!valid()) {
        return tr("Choose a time from %1 to %2.").arg(label(first), label(last));
    }
    return QString();
}

QString WorklogSplitStore::earlierRange() const {
    const std::optional<QDateTime> at = insideSplit();
    if (!at || !original_) {
        return QString();
    }
    return tr("%1 to %2").arg(label(original_->start), label(*at));
}

QString WorklogSplitStore::laterRange() const {
    const std::optional<QDateTime> at = insideSplit();
    if (!at || !original_) {
        return QString();
    }
    return tr("%1 to %2").arg(label(*at), original_->end ? label(*original_->end) : tr("now"));
}

qint64 WorklogSplitStore::earlierSeconds() const {
    const std::optional<QDateTime> at = insideSplit();
    return at && original_ ? original_->start.secsTo(*at) : 0;
}

qint64 WorklogSplitStore::laterSeconds() const {
    const std::optional<QDateTime> at = insideSplit();
    return at ? at->secsTo(upperBound()) : 0;
}

QString WorklogSplitStore::taskIdOfHalf(const QString &half) const {
    return moving_ && movedHalf_ == half ? destination_->selectedTaskId() : sourceTaskId();
}

QString WorklogSplitStore::earlierTaskId() const {
    return taskIdOfHalf(QStringLiteral("earlier"));
}

QString WorklogSplitStore::laterTaskId() const {
    return taskIdOfHalf(QStringLiteral("later"));
}

void WorklogSplitStore::setMoving(bool moving) {
    if (moving_ == moving) {
        return;
    }
    moving_ = moving;
    setError(QString());
    // The search only matters while a half moves, so a dialog without a move never asks the core.
    if (!moving_) {
        destination_->reset();
    } else if (active_) {
        destination_->begin(sourceTaskId());
    }
    emit moveChanged();
    refreshPreview();
}

void WorklogSplitStore::setMovedHalf(const QString &half) {
    const bool known = half == QStringLiteral("earlier") || half == QStringLiteral("later");
    if (!known || movedHalf_ == half) {
        return;
    }
    movedHalf_ = half;
    setError(QString());
    emit moveChanged();
    refreshPreview();
}

bool WorklogSplitStore::canSplit() const {
    return active_ && !pending_ && valid() &&
           (!moving_ || (destination_->fresh() && destination_->currentIndex() >= 0));
}

bool WorklogSplitStore::begin(const QString &worklogId) {
    const std::optional<WorklogItem> item = history_->worklog(worklogId);
    if (!item) {
        return false;
    }
    ++session_;
    original_ = item;
    active_ = true;
    const QDateTime now = clock_->now();
    // The last instant of the worklog; one that ends at midnight stays on its start day.
    const QDateTime lastInstant = item->end.value_or(now).addMSecs(-1);
    needsDate_ = item->start.toLocalTime().date() != lastInstant.toLocalTime().date();
    offered_ = offeredSplit(*item, now);
    offeredDate_ = date_ = LocalFields::date(needsDate_ ? offered_ : item->start);
    offeredTime_ = time_ = LocalFields::time(offered_);
    timeZone_ = LocalFields::zone(item->start);
    moving_ = false;
    movedHalf_ = QStringLiteral("later");
    setPending(false);
    setError(QString());
    destination_->reset();
    emit begun();
    emit fieldsChanged();
    emit moveChanged();
    refreshPreview();
    return true;
}

void WorklogSplitStore::cancel() {
    ++session_;
    active_ = false;
    destination_->reset();
    refreshCanSplit();
}

void WorklogSplitStore::split() {
    const std::optional<QDateTime> at = insideSplit();
    if (!canSplit() || !original_ || !at) {
        return;
    }
    // Copies, because the setters below may change the members the analyzer would check.
    const WorklogItem original = *original_;
    const QDateTime &instant = *at;
    const QString half = moving_ ? movedHalf_ : QString();
    const QString target = moving_ ? destination_->selectedTaskId() : QString();
    setError(QString());
    setPending(true);
    const int session = session_;
    QPointer<WorklogSplitStore> self(this);
    gateway_->splitWorklog(original.id, original.taskId, original.startText, original.endText, instant, half, target,
                           clock_->now(), [self, session](const BridgeReply &reply) {
        if (!self) {
            return;
        }
        if (session == self->session_) {
            self->finish(reply);
        }
        emit self->refreshRequested();
    });
}

void WorklogSplitStore::fieldEdited(QString &field, const QString &text) {
    if (field == text) {
        return;
    }
    field = text;
    setError(QString());
    emit fieldsChanged();
    refreshPreview();
}

void WorklogSplitStore::refreshPreview() {
    emit previewChanged();
    refreshCanSplit();
}

void WorklogSplitStore::refreshCanSplit() {
    const bool next = canSplit();
    if (next != canSplit_) {
        canSplit_ = next;
        emit canSplitChanged();
    }
}

void WorklogSplitStore::setPending(bool pending) {
    if (pending_ != pending) {
        pending_ = pending;
        emit pendingChanged();
        refreshCanSplit();
    }
}

void WorklogSplitStore::setError(const QString &error) {
    if (error_ != error) {
        error_ = error;
        emit errorChanged();
    }
}

void WorklogSplitStore::finish(const BridgeReply &reply) {
    setPending(false);
    if (reply.ok) {
        emit splitCompleted();
    } else {
        setError(reply.userMessage(
            tr("The split could not be confirmed. Check the reloaded history before splitting again.")));
    }
}
