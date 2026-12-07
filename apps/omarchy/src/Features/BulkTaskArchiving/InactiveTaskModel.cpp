#include "Features/BulkTaskArchiving/InactiveTaskModel.h"

QHash<int, QByteArray> InactiveTaskModel::roleNames() const {
    return {{IdRole, "taskId"}, {NameRole, "name"}, {ColorNameRole, "colorName"}};
}

QVariant InactiveTaskModel::value(const InactiveTask &row, int role) const {
    switch (role) {
    case IdRole:
        return row.id;
    case NameRole:
        return row.name;
    case ColorNameRole:
        return row.colorName;
    default:
        return {};
    }
}
