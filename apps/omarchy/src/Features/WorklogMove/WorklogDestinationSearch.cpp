#include "Features/WorklogMove/WorklogDestinationSearch.h"

#include <QJsonArray>
#include <QJsonObject>
#include <QPointer>
#include <QVariantMap>

#include "Contracts/TrackerGateway.h"

WorklogDestinationSearch::WorklogDestinationSearch(TrackerGateway *gateway, QObject *parent)
    : QObject(parent), gateway_(gateway) {}

void WorklogDestinationSearch::setQuery(const QString &text) {
    if (!active_ || query_ == text) {
        return;
    }
    query_ = text;
    emit queryChanged();
    search();
}

int WorklogDestinationSearch::currentIndex() const {
    for (int index = 0; index < candidates_.size(); ++index) {
        if (candidates_.at(index).toMap().value(QStringLiteral("id")).toString() == selectedId_) {
            return index;
        }
    }
    return -1;
}

void WorklogDestinationSearch::begin(const QString &sourceTaskId) {
    sourceTaskId_ = sourceTaskId;
    active_ = true;
    query_.clear();
    candidates_.clear();
    selectedId_.clear();
    setError(QString());
    emit queryChanged();
    emit candidatesChanged();
    emit selectionChanged();
    search();
}

void WorklogDestinationSearch::cancel() {
    ++generation_;
    active_ = false;
    setSearchState(false, false);
}

void WorklogDestinationSearch::reset() {
    cancel();
    const bool hadQuery = !query_.isEmpty();
    const bool hadCandidates = !candidates_.isEmpty();
    query_.clear();
    candidates_.clear();
    setError(QString());
    if (hadQuery) {
        emit queryChanged();
    }
    if (hadCandidates) {
        emit candidatesChanged();
    }
    setSelectedTaskId(QString());
}

void WorklogDestinationSearch::moveSelection(int step) {
    select(currentIndex() + step);
}

void WorklogDestinationSearch::select(int index) {
    if (candidates_.isEmpty()) {
        return;
    }
    const int bounded = qBound(0, index, static_cast<int>(candidates_.size()) - 1);
    setSelectedTaskId(candidates_.at(bounded).toMap().value(QStringLiteral("id")).toString());
}

void WorklogDestinationSearch::search() {
    const int generation = ++generation_;
    // A new search starts without the old failure, so an identical failure shows again.
    setError(QString());
    setSearchState(true, false);
    QPointer<WorklogDestinationSearch> self(this);
    gateway_->moveCandidates(sourceTaskId_, query_, [self, generation](const BridgeReply &reply) {
        if (self && generation == self->generation_) {
            self->acceptCandidates(reply);
        }
    });
}

void WorklogDestinationSearch::acceptCandidates(const BridgeReply &reply) {
    if (!reply.ok || !reply.data.isArray()) {
        // The old results stay visible, but they no longer answer the query.
        setError(reply.ok ? tr("The task search could not be read") : reply.error);
        setSearchState(false, false);
        return;
    }
    QVariantList next;
    for (const auto &entry : reply.data.toArray()) {
        const QJsonObject object = entry.toObject();
        const QString id = object.value(QStringLiteral("id")).toString();
        if (!id.isEmpty()) {
            next.append(QVariantMap{{QStringLiteral("id"), id},
                                    {QStringLiteral("name"), object.value(QStringLiteral("name")).toString()}});
        }
    }
    candidates_ = next;
    emit candidatesChanged();
    // Keep the chosen task while it is still listed; otherwise the best match is chosen.
    const bool stillListed = currentIndex() >= 0;
    if (!stillListed) {
        setSelectedTaskId(next.isEmpty() ? QString() : next.first().toMap().value(QStringLiteral("id")).toString());
    }
    setSearchState(false, true);
}

void WorklogDestinationSearch::setSelectedTaskId(const QString &taskId) {
    if (selectedId_ != taskId) {
        selectedId_ = taskId;
        emit selectionChanged();
    }
}

void WorklogDestinationSearch::setSearchState(bool searching, bool fresh) {
    if (searching_ != searching || fresh_ != fresh) {
        searching_ = searching;
        fresh_ = fresh;
        emit searchStateChanged();
    }
}

void WorklogDestinationSearch::setError(const QString &error) {
    if (error_ != error) {
        error_ = error;
        emit errorChanged();
    }
}
