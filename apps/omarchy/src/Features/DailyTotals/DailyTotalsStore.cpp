#include "Features/DailyTotals/DailyTotalsStore.h"

#include <QVariantMap>
#include <algorithm>
#include <numeric>

#include "Features/TaskCatalog/TaskCatalogStore.h"
#include "Features/Tracking/TrackingStore.h"
#include "Shared/DisplayClock.h"
#include "Shared/TaskColor.h"

DailyTotalsStore::DailyTotalsStore(TaskCatalogStore *catalog, TrackingStore *tracking, DisplayClock *clock,
                                   QObject *parent)
    : QObject(parent), catalog_(catalog), tracking_(tracking), clock_(clock) {
    connect(clock_, &DisplayClock::ticked, this, [this] {
        if (report_ && tracking_->running()) {
            emit totalsChanged();
        }
    });
    // Yesterday's report no longer covers today; the next refresh brings a new one.
    connect(clock_, &DisplayClock::dayChanged, this, &DailyTotalsStore::reset);
    connect(tracking_, &TrackingStore::stateChanged, this, &DailyTotalsStore::totalsChanged);
    connect(catalog_, &TaskCatalogStore::tasksChanged, this, &DailyTotalsStore::totalsChanged);
}

void DailyTotalsStore::accept(const std::optional<DailyReport> &report) {
    if (!report) {
        // A failed report keeps the last totals of today, marked as cached.
        if (report_ && !cached_) {
            cached_ = true;
            emit totalsChanged();
        }
        return;
    }
    // A report requested before midnight arrives after it; yesterday's totals are not today's.
    if (report->cutoff.toLocalTime().date() != clock_->now().toLocalTime().date()) {
        return;
    }
    report_ = report;
    cached_ = false;
    emit totalsChanged();
}

void DailyTotalsStore::reset() {
    if (!report_) {
        return;
    }
    report_.reset();
    cached_ = false;
    emit totalsChanged();
}

QHash<QString, qint64> DailyTotalsStore::seconds() const {
    QHash<QString, qint64> result;
    if (!report_) {
        return result;
    }
    for (auto it = report_->microseconds.cbegin(); it != report_->microseconds.cend(); ++it) {
        result.insert(it.key(), it.value() / 1000000);
    }
    // The report counted the running worklog up to its cutoff; add the time since then.
    if (const std::optional<WorklogItem> &running = tracking_->runningWorklog()) {
        const QDateTime from = std::max(report_->cutoff, running->start);
        const QDateTime dayStart = clock_->dayStart();
        const QDateTime counted = std::max(from, dayStart);
        const qint64 extra = qMax<qint64>(0, counted.secsTo(clock_->now()));
        result[running->taskId] += extra;
    }
    return result;
}

namespace {

qint64 sum(const QList<QPair<QString, qint64>> &rows) {
    return std::accumulate(rows.cbegin(), rows.cend(), qint64{0},
                           [](qint64 total, const auto &row) { return total + row.second; });
}

} // namespace

qint64 DailyTotalsStore::totalSeconds() const {
    const QHash<QString, qint64> values = seconds();
    return std::accumulate(values.cbegin(), values.cend(), qint64{0});
}

QList<QPair<QString, qint64>> DailyTotalsStore::ranked() const {
    QList<TaskItem> tasks;
    const QHash<QString, qint64> values = seconds();
    for (const TaskItem &task : catalog_->tasks()) {
        if (values.value(task.id) > 0) {
            tasks.append(task);
        }
    }
    QList<QPair<QString, qint64>> rows;
    for (const TaskItem &task : byTimeToday(tasks, values)) {
        rows.append({task.id, values.value(task.id)});
    }
    return rows;
}

QList<TaskItem> DailyTotalsStore::byTimeToday(QList<TaskItem> tasks, const QHash<QString, qint64> &seconds) {
    std::sort(tasks.begin(), tasks.end(), [&seconds](const TaskItem &left, const TaskItem &right) {
        const qint64 leftSeconds = seconds.value(left.id);
        const qint64 rightSeconds = seconds.value(right.id);
        if (leftSeconds != rightSeconds) {
            return leftSeconds > rightSeconds;
        }
        if (left.name != right.name) {
            return left.name < right.name;
        }
        return left.id < right.id;
    });
    return tasks;
}

QVariantList DailyTotalsStore::shares() const {
    const QList<QPair<QString, qint64>> rows = ranked();
    const qint64 total = sum(rows);
    QVariantList result;
    for (const auto &row : rows) {
        result.append(QVariantMap{{QStringLiteral("taskId"), row.first},
                                  {QStringLiteral("colorName"), TaskColor::nameFor(row.first)},
                                  {QStringLiteral("seconds"), row.second},
                                  {QStringLiteral("fraction"), static_cast<double>(row.second) / total}});
    }
    return result;
}

QString DailyTotalsStore::leaderTaskId() const {
    const QList<QPair<QString, qint64>> rows = ranked();
    return rows.isEmpty() ? QString() : rows.first().first;
}

int DailyTotalsStore::leaderPercent() const {
    const QList<QPair<QString, qint64>> rows = ranked();
    const qint64 total = sum(rows);
    return total == 0 ? 0 : static_cast<int>((rows.first().second * 100 + total / 2) / total);
}

qint64 DailyTotalsStore::secondsFor(const QString &taskId) const {
    return report_ ? seconds().value(taskId) : -1;
}
