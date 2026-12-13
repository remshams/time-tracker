#pragma once

#include <QColor>

#include "Shared/KeyedListModel.h"

struct TaskRow {
    QString id;
    QString name;
    QColor taskColor;
    QString lastWorked;
    bool archived = false;
    // The latest start is today. Time today without it comes from a worklog across midnight.
    bool startedToday = false;

    QString key() const { return id; }
    bool operator==(const TaskRow &other) const = default;
};

// The rows of one sidebar tab, in display order.
class TaskListModel : public KeyedListModel<TaskRow> {
    Q_OBJECT
public:
    enum Role { IdRole = Qt::UserRole + 1, NameRole, TaskColorRole, LastWorkedRole, ArchivedRole, StartedTodayRole };

    using KeyedListModel::KeyedListModel;

    QHash<int, QByteArray> roleNames() const override;
    Q_INVOKABLE int indexOf(const QString &taskId) const;

protected:
    QVariant value(const TaskRow &row, int role) const override;
};
