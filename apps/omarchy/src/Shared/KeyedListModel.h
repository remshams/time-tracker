#pragma once

#include <QAbstractListModel>
#include <QList>

// A list model whose rows carry a stable key. setRows() turns a new list into row removes,
// moves and inserts, and emits dataChanged only for the roles that differ. A view keeps the
// delegate of every row that is still there, with its open menu, focus and scroll position.
// A store that handed QML a new QVariantList on every poll or clock tick would recreate all
// of them instead (ADR 0039).
//
// Row needs `QString key() const`, unique within one list. A subclass adds Q_OBJECT and
// implements roleNames() and value().
template <typename Row> class KeyedListModel : public QAbstractListModel {
public:
    using QAbstractListModel::QAbstractListModel;

    int rowCount(const QModelIndex &parent = QModelIndex()) const override {
        return parent.isValid() ? 0 : static_cast<int>(rows_.size());
    }

    QVariant data(const QModelIndex &index, int role) const override {
        if (!index.isValid() || index.row() >= rows_.size()) {
            return {};
        }
        return value(rows_.at(index.row()), role);
    }

    const QList<Row> &rows() const { return rows_; }

    // The index of the row with `key`, or -1.
    int indexOfKey(const QString &key) const { return indexOf(rows_, key, 0); }

    void setRows(const QList<Row> &next) {
        // Remove from the back, so the rows still to check keep their indexes. Each run of
        // neighbouring rows goes in one remove: a ListView sent one remove per row of a run at
        // the end of the list kept one of their delegates on screen (Qt 6.12).
        for (int last = static_cast<int>(rows_.size()) - 1; last >= 0; --last) {
            if (indexOf(next, rows_.at(last).key(), 0) >= 0) {
                continue;
            }
            int first = last;
            while (first > 0 && indexOf(next, rows_.at(first - 1).key(), 0) < 0) {
                --first;
            }
            beginRemoveRows(QModelIndex(), first, last);
            rows_.remove(first, last - first + 1);
            endRemoveRows();
            last = first;
        }
        // Rows before `row` already match `next`, so a kept row is found at `row` or later.
        for (int row = 0; row < next.size(); ++row) {
            const int found = indexOf(rows_, next.at(row).key(), row);
            if (found < 0) {
                beginInsertRows(QModelIndex(), row, row);
                rows_.insert(row, next.at(row));
                endInsertRows();
                continue;
            }
            if (found != row) {
                beginMoveRows(QModelIndex(), found, found, QModelIndex(), row);
                rows_.move(found, row);
                endMoveRows();
            }
            update(row, next.at(row));
        }
        // Only a key that appeared twice in the old list leaves rows behind.
        if (rows_.size() > next.size()) {
            beginRemoveRows(QModelIndex(), static_cast<int>(next.size()), static_cast<int>(rows_.size()) - 1);
            rows_.resize(next.size());
            endRemoveRows();
        }
    }

protected:
    virtual QVariant value(const Row &row, int role) const = 0;

private:
    void update(int row, const Row &next) {
        QList<int> changed;
        const QList<int> roles = roleNames().keys();
        for (const int role : roles) {
            if (value(rows_.at(row), role) != value(next, role)) {
                changed.append(role);
            }
        }
        rows_[row] = next;
        if (!changed.isEmpty()) {
            emit dataChanged(index(row), index(row), changed);
        }
    }

    static int indexOf(const QList<Row> &rows, const QString &key, int from) {
        for (int row = from; row < rows.size(); ++row) {
            if (rows.at(row).key() == key) {
                return row;
            }
        }
        return -1;
    }

    QList<Row> rows_;
};
