#include <QTest>

#include "ModelSpy.h"
#include "Shared/KeyedListModel.h"
#include "TestRegistry.h"

namespace {

struct Item {
    QString id;
    QString text;

    QString key() const { return id; }
};

class ItemModel : public KeyedListModel<Item> {
public:
    enum Role { IdRole = Qt::UserRole + 1, TextRole };

    using KeyedListModel::KeyedListModel;

    QHash<int, QByteArray> roleNames() const override { return {{IdRole, "itemId"}, {TextRole, "text"}}; }

protected:
    QVariant value(const Item &row, int role) const override {
        return role == IdRole ? QVariant(row.id) : role == TextRole ? QVariant(row.text) : QVariant();
    }
};

QStringList keys(const ItemModel &model) {
    QStringList result;
    for (const Item &item : model.rows()) {
        result.append(item.id + QLatin1Char('=') + item.text);
    }
    return result;
}

} // namespace

class KeyedListModelTests : public QObject {
    Q_OBJECT
private slots:
    void removesMovesInsertsAndChangesInOnePass() {
        ItemModel model;
        model.setRows({{"a", "A"}, {"b", "B"}, {"c", "C"}, {"d", "D"}});
        ModelSpy spy(&model);
        model.setRows({{"d", "D"}, {"e", "E"}, {"b", "B2"}, {"a", "A"}});
        QCOMPARE(keys(model), (QStringList{"d=D", "e=E", "b=B2", "a=A"}));
        QVERIFY(spy.reset.isEmpty());
        QCOMPARE(spy.removed.count(), 1);
        QCOMPARE(spy.inserted.count(), 1);
        QVERIFY(spy.moved.count() >= 1);
        QCOMPARE(spy.changed.count(), 1);
        QCOMPARE(spy.changedRows(), (QList<int>{2}));
        QCOMPARE(spy.changedRoles(0), (QList<int>{ItemModel::TextRole}));
    }

    void dataAnswersOnlyValidRows() {
        ItemModel model;
        model.setRows({{"a", "A"}});
        QCOMPARE(model.rowCount(), 1);
        QCOMPARE(model.rowCount(model.index(0)), 0);
        QCOMPARE(model.data(model.index(0), ItemModel::TextRole).toString(), QStringLiteral("A"));
        QVERIFY(!model.data(QModelIndex(), ItemModel::TextRole).isValid());
        QVERIFY(!model.data(model.index(0).siblingAtRow(1), ItemModel::TextRole).isValid());
    }

    void aKeyTwiceInTheNewListIsInsertedTwice() {
        ItemModel model;
        model.setRows({{"a", "A"}});
        model.setRows({{"a", "A"}, {"a", "A2"}});
        QCOMPARE(keys(model), (QStringList{"a=A", "a=A2"}));
    }

    void aKeyTwiceInTheOldListLeavesNoRowBehind() {
        ItemModel model;
        model.setRows({{"a", "A"}, {"a", "A2"}, {"b", "B"}});
        ModelSpy spy(&model);
        model.setRows({{"a", "A"}, {"b", "B"}});
        QCOMPARE(keys(model), (QStringList{"a=A", "b=B"}));
        QCOMPARE(spy.removed.count(), 1);
        QCOMPARE(spy.removed.first().at(1).toInt(), 2);
        QCOMPARE(spy.removed.first().at(2).toInt(), 2);
    }

    void anEmptyListRemovesEveryRow() {
        ItemModel model;
        model.setRows({{"a", "A"}, {"b", "B"}});
        ModelSpy spy(&model);
        model.setRows({});
        QVERIFY(model.rows().isEmpty());
        QCOMPARE(spy.removed.count(), 1);
        QCOMPARE(spy.removed.first().at(1).toInt(), 0);
        QCOMPARE(spy.removed.first().at(2).toInt(), 1);
        QVERIFY(spy.reset.isEmpty());
    }

    // A view sent one remove per row of a run at the end of the list kept a delegate on screen.
    void neighbouringRowsGoInOneRemove() {
        ItemModel model;
        model.setRows({{"a", "A"}, {"b", "B"}, {"c", "C"}, {"d", "D"}, {"e", "E"}});
        ModelSpy spy(&model);
        model.setRows({{"a", "A"}, {"c", "C"}});
        QCOMPARE(keys(model), (QStringList{"a=A", "c=C"}));
        QCOMPARE(spy.removed.count(), 2);
        QCOMPARE(spy.removed.at(0).at(1).toInt(), 3);
        QCOMPARE(spy.removed.at(0).at(2).toInt(), 4);
        QCOMPARE(spy.removed.at(1).at(1).toInt(), 1);
        QCOMPARE(spy.removed.at(1).at(2).toInt(), 1);
    }
};

REGISTER_TEST(KeyedListModelTests)
#include "KeyedListModelTests.moc"
