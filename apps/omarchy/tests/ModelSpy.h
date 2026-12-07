#pragma once

#include <QAbstractItemModel>
#include <QSignalSpy>
#include <algorithm>

// Records how a list model changes, so a test can check that an update kept the rows and
// their delegates: no reset, no insert, remove or move, and dataChanged only where values changed.
struct ModelSpy {
    explicit ModelSpy(QAbstractItemModel *model)
        : reset(model, &QAbstractItemModel::modelReset), inserted(model, &QAbstractItemModel::rowsInserted),
          removed(model, &QAbstractItemModel::rowsRemoved), moved(model, &QAbstractItemModel::rowsMoved),
          changed(model, &QAbstractItemModel::dataChanged) {}

    // No row was added, dropped, moved or reset.
    bool rowsKept() const { return reset.isEmpty() && inserted.isEmpty() && removed.isEmpty() && moved.isEmpty(); }
    // The first row of each dataChanged emission.
    QList<int> changedRows() const {
        QList<int> rows;
        for (const QList<QVariant> &arguments : changed) {
            rows.append(arguments.at(0).toModelIndex().row());
        }
        return rows;
    }
    // The roles of one dataChanged emission, sorted.
    QList<int> changedRoles(int emission) const {
        QList<int> roles = changed.at(emission).at(2).value<QList<int>>();
        std::sort(roles.begin(), roles.end());
        return roles;
    }

    QSignalSpy reset;
    QSignalSpy inserted;
    QSignalSpy removed;
    QSignalSpy moved;
    QSignalSpy changed;
};
