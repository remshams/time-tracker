#include "Features/TaskCatalog/TaskListModel.h"

QVariant TaskListModel::value(const TaskRow &row, int role) const {
    switch (role) {
    case IdRole:
        return row.id;
    case NameRole:
        return row.name;
    case TaskColorRole:
        return row.taskColor;
    case LastWorkedRole:
        return row.lastWorked;
    case ArchivedRole:
        return row.archived;
    case StartedTodayRole:
        return row.startedToday;
    default:
        return {};
    }
}

QHash<int, QByteArray> TaskListModel::roleNames() const {
    return {{IdRole, "taskId"},           {NameRole, "name"},
            {TaskColorRole, "taskColor"}, {LastWorkedRole, "lastWorked"},
            {ArchivedRole, "archived"},   {StartedTodayRole, "startedToday"}};
}

int TaskListModel::indexOf(const QString &taskId) const {
    return indexOfKey(taskId);
}
