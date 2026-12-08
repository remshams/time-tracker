#include "Features/TaskCatalog/TaskListModel.h"

QVariant TaskListModel::value(const TaskRow &row, int role) const {
    switch (role) {
    case IdRole:
        return row.id;
    case NameRole:
        return row.name;
    case ColorNameRole:
        return row.colorName;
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
            {ColorNameRole, "colorName"}, {LastWorkedRole, "lastWorked"},
            {ArchivedRole, "archived"},   {StartedTodayRole, "startedToday"}};
}

int TaskListModel::indexOf(const QString &taskId) const {
    for (int row = 0; row < rows().size(); ++row) {
        if (rows().at(row).id == taskId) {
            return row;
        }
    }
    return -1;
}
