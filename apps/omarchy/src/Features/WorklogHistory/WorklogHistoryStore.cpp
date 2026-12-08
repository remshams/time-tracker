#include "Features/WorklogHistory/WorklogHistoryStore.h"

#include "Contracts/TrackerGateway.h"
#include "Features/TaskCatalog/TaskCatalogStore.h"
#include "Shared/DisplayClock.h"

WorklogHistoryStore::WorklogHistoryStore(TrackerGateway *gateway, TaskCatalogStore *catalog, DisplayClock *clock,
                                         QObject *parent)
    : QObject(parent), gateway_(gateway), catalog_(catalog), clock_(clock) {
    connect(catalog_, &TaskCatalogStore::selectionChanged, this, [this] { selectTask(catalog_->selectedTaskId()); });
    connect(clock_, &DisplayClock::ticked, this, [this] {
        // The running bar grows on the axis once a minute; the running row's time ticks in QML.
        const qint64 minute = clock_->now().toSecsSinceEpoch() / 60;
        if (minute != shownMinute_ && !worklogs_.isEmpty() && worklogs_.first().isRunning()) {
            shownMinute_ = minute;
            regroup();
        }
    });
    connect(clock_, &DisplayClock::dayChanged, this, &WorklogHistoryStore::regroup);
}

void WorklogHistoryStore::regroup() {
    QString failure;
    std::optional<WorklogDays> grouped = WorklogDays::group(worklogs_, clock_->now(), hasMore(), &failure);
    if (!grouped) {
        // The rows stay in the list; only the timeline can't show them.
        setError(failure);
    }
    days_ = grouped.value_or(WorklogDays());
    // The timeline updates its rows in place, so unchanged rows keep their delegates.
    timeline_.setDays(days_.days);
    emit daysChanged();
}

std::optional<WorklogItem> WorklogHistoryStore::worklog(const QString &worklogId) const {
    for (const WorklogItem &item : worklogs_) {
        if (item.id == worklogId) {
            return item;
        }
    }
    return std::nullopt;
}

void WorklogHistoryStore::reload() {
    // After clear() the store has no task, but the catalog may still select one, for
    // example after reconnecting to a source with the same tasks.
    if (taskId_.isEmpty()) {
        taskId_ = catalog_->selectedTaskId();
        emit rowsChanged();
    }
    if (!taskId_.isEmpty()) {
        request(QString());
    }
}

void WorklogHistoryStore::loadMore() {
    if (!loading_ && hasMore()) {
        request(nextCursor_);
    }
}

void WorklogHistoryStore::clear() {
    page_.reset();
    taskId_.clear();
    worklogs_.clear();
    nextCursor_.clear();
    loaded_ = false;
    setLoading(false);
    setError(QString());
    emit rowsChanged();
    regroup();
}

void WorklogHistoryStore::selectTask(const QString &taskId) {
    if (taskId == taskId_) {
        return;
    }
    clear();
    taskId_ = taskId;
    emit rowsChanged();
    reload();
}

void WorklogHistoryStore::request(const QString &cursor) {
    setLoading(true);
    gateway_->history(taskId_, cursor, page_.start([this, cursor](const BridgeReply &reply) {
        setLoading(false);
        const std::optional<HistoryPage> page = reply.ok ? HistoryPage::fromJson(reply.data) : std::nullopt;
        if (!page) {
            setError(reply.ok ? tr("The history could not be read") : reply.error);
            return;
        }
        setError(QString());
        if (cursor.isEmpty() || page->reset) {
            worklogs_ = page->worklogs;
        } else {
            worklogs_.append(page->worklogs);
        }
        nextCursor_ = page->nextCursor;
        loaded_ = true;
        emit rowsChanged();
        regroup();
    }));
}

void WorklogHistoryStore::setLoading(bool loading) {
    if (loading_ != loading) {
        loading_ = loading;
        emit loadingChanged();
    }
}

void WorklogHistoryStore::setError(const QString &error) {
    if (error_ != error) {
        error_ = error;
        emit errorChanged();
    }
}
