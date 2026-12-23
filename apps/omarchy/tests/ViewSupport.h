#pragma once

#include <QQuickItem>
#include <QString>
#include <functional>

// Helpers the view tests share.
namespace ViewSupport {

// The first item at or below `item` that `matches`, searched through the visual tree.
inline QQuickItem *findItem(QQuickItem *item, const std::function<bool(const QQuickItem *)> &matches) {
    if (matches(item)) {
        return item;
    }
    const QList<QQuickItem *> children = item->childItems();
    for (QQuickItem *child : children) {
        if (QQuickItem *found = findItem(child, matches)) {
            return found;
        }
    }
    return nullptr;
}

// The button labelled `text` at or below `item`.
inline QQuickItem *buttonNamed(QQuickItem *item, const QString &text) {
    return findItem(item, [&text](const QQuickItem *candidate) {
        return candidate->inherits("QQuickAbstractButton") && candidate->property("text").toString() == text;
    });
}

} // namespace ViewSupport
