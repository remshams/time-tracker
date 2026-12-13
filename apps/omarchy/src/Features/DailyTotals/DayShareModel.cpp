#include "Features/DailyTotals/DayShareModel.h"

QHash<int, QByteArray> DayShareModel::roleNames() const {
    return {{TaskIdRole, "taskId"}, {TaskColorRole, "taskColor"}, {SecondsRole, "seconds"}, {FractionRole, "fraction"}};
}

QVariant DayShareModel::value(const DayShare &row, int role) const {
    switch (role) {
    case TaskIdRole:
        return row.taskId;
    case TaskColorRole:
        return row.taskColor;
    case SecondsRole:
        return row.seconds;
    case FractionRole:
        return row.fraction;
    default:
        return {};
    }
}
