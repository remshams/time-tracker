#pragma once

#include <QColor>

#include "Shared/KeyedListModel.h"

// A task the preview would archive.
struct InactiveTask {
    QString id;
    QString name;
    QColor taskColor;

    QString key() const { return id; }
};

// The tasks of the shown preview. Loading the preview again keeps the rows of the tasks it
// still lists.
class InactiveTaskModel : public KeyedListModel<InactiveTask> {
    Q_OBJECT
public:
    enum Role { IdRole = Qt::UserRole + 1, NameRole, TaskColorRole };

    using KeyedListModel::KeyedListModel;

    QHash<int, QByteArray> roleNames() const override;

protected:
    QVariant value(const InactiveTask &row, int role) const override;
};
