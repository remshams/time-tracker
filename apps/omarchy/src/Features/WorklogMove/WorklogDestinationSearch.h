#pragma once

#include <QObject>
#include <QString>
#include <QVariantList>

#include "Contracts/BridgeReply.h"

class TrackerGateway;

// The destination search of a dialog that moves worklog time: the query, the matching tasks
// and the chosen one. It asks the core once per query change and drops answers for an older
// query. Results of the previous query stay on screen while a new search runs, but they no
// longer count as fresh. The dialog's store owns one instance and decides when a search runs.
// This is the Qt counterpart of the SwiftUI WorklogDestinationSearch.
class WorklogDestinationSearch : public QObject {
    Q_OBJECT
    Q_PROPERTY(QString query READ query WRITE setQuery NOTIFY queryChanged)
    // [{id, name}] in the order the core ranks them.
    Q_PROPERTY(QVariantList candidates READ candidates NOTIFY candidatesChanged)
    Q_PROPERTY(int currentIndex READ currentIndex NOTIFY selectionChanged)
    Q_PROPERTY(bool searching READ searching NOTIFY searchStateChanged)
    // Whether the shown candidates answer the current query.
    Q_PROPERTY(bool fresh READ fresh NOTIFY searchStateChanged)
    // Why the last search failed; empty while it hasn't.
    Q_PROPERTY(QString error READ error NOTIFY errorChanged)
public:
    WorklogDestinationSearch(TrackerGateway *gateway, QObject *parent = nullptr);

    QString query() const { return query_; }
    // Searches for the new text. Ignored while no search is active.
    void setQuery(const QString &text);
    QVariantList candidates() const { return candidates_; }
    int currentIndex() const;
    QString selectedTaskId() const { return selectedId_; }
    bool searching() const { return searching_; }
    bool fresh() const { return fresh_; }
    QString error() const { return error_; }

    // Clears the previous search and searches for an empty query. The core leaves the
    // source task out of the candidates.
    void begin(const QString &sourceTaskId);
    // Stops the search and drops answers that are still on their way. The state stays.
    void cancel();
    // Cancels and clears the query, the candidates, the choice and the error.
    void reset();
    // Selects the previous or next candidate, stopping at the ends.
    Q_INVOKABLE void moveSelection(int step);
    Q_INVOKABLE void select(int index);

signals:
    void queryChanged();
    void candidatesChanged();
    void selectionChanged();
    void searchStateChanged();
    void errorChanged();

private:
    void search();
    void acceptCandidates(const BridgeReply &reply);
    void setSelectedTaskId(const QString &taskId);
    void setSearchState(bool searching, bool fresh);
    void setError(const QString &error);

    TrackerGateway *gateway_;
    QString sourceTaskId_;
    bool active_ = false;
    QString query_;
    QVariantList candidates_;
    QString selectedId_;
    bool searching_ = false;
    bool fresh_ = false;
    QString error_;
    // Each search takes a new generation; answers for an older one are dropped.
    int generation_ = 0;
};
