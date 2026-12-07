#include "Features/WorklogMove/DestinationCandidateModel.h"

QHash<int, QByteArray> DestinationCandidateModel::roleNames() const {
    return {{IdRole, "taskId"}, {NameRole, "name"}};
}

QVariant DestinationCandidateModel::value(const DestinationCandidate &row, int role) const {
    switch (role) {
    case IdRole:
        return row.id;
    case NameRole:
        return row.name;
    default:
        return {};
    }
}
