#pragma once

#include "Shared/KeyedListModel.h"

// A task the worklog time can move to.
struct DestinationCandidate {
    QString id;
    QString name;

    QString key() const { return id; }
};

// The candidates of a destination search, in the order the core ranks them. A new answer
// keeps the rows of tasks that are still listed.
class DestinationCandidateModel : public KeyedListModel<DestinationCandidate> {
    Q_OBJECT
public:
    enum Role { IdRole = Qt::UserRole + 1, NameRole };

    using KeyedListModel::KeyedListModel;

    QHash<int, QByteArray> roleNames() const override;

protected:
    QVariant value(const DestinationCandidate &row, int role) const override;
};
