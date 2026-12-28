#include "Features/WorklogMove/WorklogDestinationSearch.h"

#include <QJsonArray>
#include <QJsonObject>

#include "Contracts/BridgeReply.h"
#include "Contracts/TrackerGateway.h"

WorklogDestinationSearch::WorklogDestinationSearch(TrackerGateway *gateway, QObject *parent)
    : QObject(parent), gateway_(gateway) {}

void WorklogDestinationSearch::setQuery(const QString &text) {
    if (!active_ || query_ == text) {
        return;
    }
    query_ = text;
    userChose_ = false;
    emit queryChanged();
    search();
}

int WorklogDestinationSearch::currentIndex() const {
    const QList<DestinationCandidate> &rows = candidates_.rows();
    for (int index = 0; index < rows.size(); ++index) {
        if (rows.at(index).id == selectedId_) {
            return index;
        }
    }
    return -1;
}

void WorklogDestinationSearch::begin(const QString &sourceTaskId) {
    reset();
    sourceTaskId_ = sourceTaskId;
    active_ = true;
    search();
}

void WorklogDestinationSearch::reset() {
    search_.reset();
    active_ = false;
    setSearchState(false, false);
    const bool hadQuery = !query_.isEmpty();
    query_.clear();
    candidates_.setRows({});
    setError(QString());
    if (hadQuery) {
        emit queryChanged();
    }
    setSelectedTaskId(QString());
}

void WorklogDestinationSearch::moveSelection(int step) {
    select(currentIndex() + step);
}

void WorklogDestinationSearch::select(int index) {
    const QList<DestinationCandidate> &rows = candidates_.rows();
    if (rows.isEmpty()) {
        return;
    }
    const int bounded = qBound(0, index, static_cast<int>(rows.size()) - 1);
    userChose_ = true;
    setSelectedTaskId(rows.at(bounded).id);
}

void WorklogDestinationSearch::search() {
    // A new search starts without the old failure, so an identical failure shows again.
    setError(QString());
    setSearchState(true, false);
    gateway_->moveCandidates(sourceTaskId_, query_,
                             search_.start([this](const BridgeReply &reply) { acceptCandidates(reply); }));
}

void WorklogDestinationSearch::acceptCandidates(const BridgeReply &reply) {
    if (!reply.ok || !reply.data.isArray()) {
        // The old results stay visible, but they no longer answer the query.
        setError(reply.ok ? tr("The task search could not be read") : reply.error);
        setSearchState(false, false);
        return;
    }
    QList<DestinationCandidate> next;
    for (const auto &entry : reply.data.toArray()) {
        const QJsonObject object = entry.toObject();
        const QString id = object.value(QStringLiteral("id")).toString();
        if (!id.isEmpty()) {
            next.append({id, object.value(QStringLiteral("name")).toString()});
        }
    }
    const int shownIndex = currentIndex();
    candidates_.setRows(next);
    // Typing selects the best match. A task the user chose since then stays while it is listed.
    const bool keepsChoice = userChose_ && currentIndex() >= 0;
    const QString selected = keepsChoice ? selectedId_ : next.isEmpty() ? QString() : next.first().id;
    if (selected != selectedId_) {
        setSelectedTaskId(selected);
    } else if (currentIndex() != shownIndex) {
        // The same task is still selected, but the ranking moved its row.
        emit currentIndexChanged();
    }
    setSearchState(false, true);
}

void WorklogDestinationSearch::setSelectedTaskId(const QString &taskId) {
    if (selectedId_ != taskId) {
        selectedId_ = taskId;
        emit selectionChanged();
        emit currentIndexChanged();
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
