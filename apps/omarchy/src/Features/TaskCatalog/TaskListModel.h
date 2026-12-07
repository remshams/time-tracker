#pragma once

#include "Shared/KeyedListModel.h"

struct TaskRow {
    QString id;
    QString name;
    QString colorName;
    QString lastWorked;
    bool archived = false;

    QString key() const { return id; }
    bool operator==(const TaskRow &other) const = default;
};

// The rows of one sidebar tab, in display order.
class TaskListModel : public KeyedListModel<TaskRow> {
    Q_OBJECT
public:
    enum Role { IdRole = Qt::UserRole + 1, NameRole, ColorNameRole, LastWorkedRole, ArchivedRole };

    using KeyedListModel::KeyedListModel;

    QHash<int, QByteArray> roleNames() const override;
    Q_INVOKABLE int indexOf(const QString &taskId) const;

protected:
    QVariant value(const TaskRow &row, int role) const override;
};
