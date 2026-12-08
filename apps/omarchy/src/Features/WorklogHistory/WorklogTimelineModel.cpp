#include "Features/WorklogHistory/WorklogTimelineModel.h"

QHash<int, QByteArray> WorklogTimelineModel::roleNames() const {
    return {
        {KindRole, "kind"},
        {RowKeyRole, "rowKey"},
        {LabelRole, "label"},
        {TotalSecondsRole, "totalSeconds"},
        {RunningWorklogIdRole, "runningWorklogId"},
        {RunningSecondsRole, "runningSeconds"},
        {RunningOffsetRole, "runningOffset"},
        {WorklogIdRole, "worklogId"},
        {RunningRole, "running"},
        {WorklogRunningRole, "worklogRunning"},
        {StartLabelRole, "startLabel"},
        {EndLabelRole, "endLabel"},
        {SecondsRole, "seconds"},
        {FromRole, "from"},
        {ToRole, "to"},
    };
}

void WorklogTimelineModel::setDays(const QList<TimelineDay> &days) {
    QList<TimelineRow> rows;
    QStringList keys;
    for (const TimelineDay &day : days) {
        TimelineDay header = day;
        header.entries.clear();
        rows.append({header, std::nullopt});
        for (const TimelineEntry &entry : day.entries) {
            rows.append({TimelineDay(), entry});
            keys.append(entry.rowKey);
        }
    }
    setRows(rows);
    if (keys != entryKeys_) {
        entryKeys_ = keys;
        emit entryKeysChanged();
    }
}

QVariant WorklogTimelineModel::value(const TimelineRow &row, int role) const {
    if (role == KindRole) {
        return row.entry ? QStringLiteral("entry") : QStringLiteral("day");
    }
    if (role == RowKeyRole) {
        return row.key();
    }
    if (!row.entry) {
        switch (role) {
        case LabelRole:
            return row.day.label;
        case TotalSecondsRole:
            return row.day.totalSeconds ? QVariant(*row.day.totalSeconds) : QVariant();
        case RunningWorklogIdRole:
            return row.day.runningWorklogId;
        case RunningSecondsRole:
            return row.day.runningSeconds;
        case RunningOffsetRole:
            return row.day.runningOffset;
        default:
            return {};
        }
    }
    const TimelineEntry &entry = *row.entry;
    switch (role) {
    case RunningOffsetRole:
        return entry.runningOffset;
    case WorklogIdRole:
        return entry.worklogId;
    case RunningRole:
        return entry.running;
    case WorklogRunningRole:
        return entry.worklogRunning;
    case StartLabelRole:
        return entry.startLabel;
    case EndLabelRole:
        return entry.endLabel;
    case SecondsRole:
        return entry.seconds;
    case FromRole:
        return entry.from;
    case ToRole:
        return entry.to;
    default:
        return {};
    }
}
