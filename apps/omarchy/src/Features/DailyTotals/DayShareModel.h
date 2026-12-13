#pragma once

#include <QColor>

#include "Shared/KeyedListModel.h"

// One task's part of today's time.
struct DayShare {
    QString taskId;
    QColor taskColor;
    qint64 seconds = 0;
    double fraction = 0;

    QString key() const { return taskId; }
};

// Today's shares, largest first. A tick changes only the running task's share and the
// fractions, so the bar's segments stay and resize.
class DayShareModel : public KeyedListModel<DayShare> {
    Q_OBJECT
public:
    enum Role { TaskIdRole = Qt::UserRole + 1, TaskColorRole, SecondsRole, FractionRole };

    using KeyedListModel::KeyedListModel;

    QHash<int, QByteArray> roleNames() const override;

protected:
    QVariant value(const DayShare &row, int role) const override;
};
