#include "Features/WorklogCorrection/WorklogCorrectionStore.h"

#include <QJsonObject>
#include <QPointer>
#include <utility>

#include "Bridge/WorklogRules.h"
#include "Contracts/TrackerGateway.h"
#include "Features/WorklogHistory/WorklogHistoryStore.h"
#include "Shared/DisplayClock.h"
#include "Shared/LocalFields.h"

WorklogCorrectionStore::WorklogCorrectionStore(TrackerGateway *gateway, WorklogHistoryStore *history,
                                               DisplayClock *clock, QObject *parent)
    : QObject(parent), gateway_(gateway), history_(history), clock_(clock) {
    connect(clock_, &DisplayClock::ticked, this, [this] {
        // A running worklog's end is the current time, so its duration preview grows.
        if (active_ && running()) {
            refreshPreview();
        }
    });
}

void WorklogCorrectionStore::setStartDate(const QString &text) {
    fieldEdited(startDate_, text);
}

void WorklogCorrectionStore::setStartTime(const QString &text) {
    fieldEdited(startTime_, text);
}

void WorklogCorrectionStore::setEndDate(const QString &text) {
    fieldEdited(endDate_, text);
}

void WorklogCorrectionStore::setEndTime(const QString &text) {
    fieldEdited(endTime_, text);
}

bool WorklogCorrectionStore::startChanged() const {
    return startDate_.trimmed() != initialStartDate_ || startTime_.trimmed() != initialStartTime_;
}

bool WorklogCorrectionStore::endChanged() const {
    return endDate_.trimmed() != initialEndDate_ || endTime_.trimmed() != initialEndTime_;
}

bool WorklogCorrectionStore::changed() const {
    return startChanged() || (!running() && endChanged());
}

namespace {

// Local fields the user changed, or null to keep the original value.
QJsonValue fields(bool changed, const QString &date, const QString &time) {
    if (!changed) {
        return QJsonValue::Null;
    }
    return QJsonObject{{QStringLiteral("date"), date.trimmed()}, {QStringLiteral("time"), time.trimmed()}};
}

} // namespace

void WorklogCorrectionStore::refreshPreview() {
    Preview next;
    if (original_) {
        const BridgeReply reply = WorklogRules::previewCorrection({
            {QStringLiteral("originalStart"), original_->startText},
            {QStringLiteral("originalEnd"),
             original_->isRunning() ? QJsonValue(QJsonValue::Null) : QJsonValue(original_->endText)},
            {QStringLiteral("start"), fields(startChanged(), startDate_, startTime_)},
            // A running worklog has no end fields; it keeps running.
            {QStringLiteral("end"), fields(!original_->isRunning() && endChanged(), endDate_, endTime_)},
            {QStringLiteral("timeZone"), WorklogRules::localTimeZone()},
            {QStringLiteral("now"), Timestamps::format(clock_->now())},
        });
        const QJsonObject preview = reply.data.toObject();
        next.startText = preview.value(QStringLiteral("start")).toString();
        next.endText = preview.value(QStringLiteral("end")).toString();
        next.durationSeconds = preview.value(QStringLiteral("durationSeconds")).toInteger();
        next.message = reply.ok ? preview.value(QStringLiteral("message")).toString() : reply.error;
    }
    preview_ = std::move(next);
    emit previewChanged();
    refreshCanSave();
}

bool WorklogCorrectionStore::canSave() const {
    return active_ && !pending_ && changed() && preview_.message.isEmpty();
}

bool WorklogCorrectionStore::begin(const QString &worklogId) {
    const std::optional<WorklogItem> item = history_->worklog(worklogId);
    if (!item) {
        return false;
    }
    ++session_;
    original_ = item;
    active_ = true;
    initialStartDate_ = startDate_ = LocalFields::date(item->start);
    initialStartTime_ = startTime_ = LocalFields::time(item->start);
    // A running worklog has no end fields.
    const QDateTime end = item->end.value_or(item->start);
    initialEndDate_ = endDate_ = item->isRunning() ? QString() : LocalFields::date(end);
    initialEndTime_ = endTime_ = item->isRunning() ? QString() : LocalFields::time(end);
    timeZone_ = LocalFields::zone(item->start);
    setPending(false);
    setError(QString());
    emit begun();
    refreshState();
    return true;
}

void WorklogCorrectionStore::cancel() {
    ++session_;
    active_ = false;
    refreshCanSave();
}

void WorklogCorrectionStore::save() {
    // A draft that can be saved has an original; the second check is for the analyzer.
    if (!canSave() || !original_) {
        return;
    }
    // Copies, because the setters below may change the members the analyzer would check.
    const WorklogItem original = *original_;
    const Preview values = preview_;
    setError(QString());
    setPending(true);
    refreshCanSave();
    const int session = session_;
    QPointer<WorklogCorrectionStore> self(this);
    gateway_->correctWorklog(original.id, original.startText, original.endText, values.startText, values.endText,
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

void WorklogCorrectionStore::fieldEdited(QString &field, const QString &text) {
    if (field == text) {
        return;
    }
    field = text;
    refreshState();
}

void WorklogCorrectionStore::refreshState() {
    emit fieldsChanged();
    refreshPreview();
}

void WorklogCorrectionStore::refreshCanSave() {
    const bool next = canSave();
    if (next != canSave_) {
        canSave_ = next;
        emit canSaveChanged();
    }
}

void WorklogCorrectionStore::setPending(bool pending) {
    if (pending_ != pending) {
        pending_ = pending;
        emit pendingChanged();
    }
}

void WorklogCorrectionStore::setError(const QString &error) {
    if (error_ != error) {
        error_ = error;
        emit errorChanged();
    }
}

void WorklogCorrectionStore::finish(const BridgeReply &reply) {
    setPending(false);
    if (reply.ok) {
        emit saved();
    } else {
        setError(reply.userMessage(
            tr("The change could not be confirmed. Check the reloaded history before trying again.")));
    }
    refreshCanSave();
}
