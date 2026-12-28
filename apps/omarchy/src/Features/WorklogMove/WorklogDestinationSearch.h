#pragma once

#include <QObject>
#include <QString>

#include "Contracts/BridgeReply.h"
#include "Features/WorklogMove/DestinationCandidateModel.h"
#include "Shared/LatestRequest.h"

class TrackerGateway;

// The destination search of a dialog that moves worklog time: the query, the matching tasks
// and the chosen one. It asks the core once per query change and drops answers for an older
// query. Results of the previous query stay on screen while a new search runs, but they no
// longer count as fresh. A new query selects its first match, unless the user picked one of
// the shown tasks after typing and it is still listed. The dialog's store owns one instance
// and decides when a search runs.
// This is the Qt counterpart of the SwiftUI WorklogDestinationSearch.
class WorklogDestinationSearch : public QObject {
    Q_OBJECT
    Q_PROPERTY(QString query READ query WRITE setQuery NOTIFY queryChanged)
    Q_PROPERTY(DestinationCandidateModel *candidates READ candidates CONSTANT)
    Q_PROPERTY(int currentIndex READ currentIndex NOTIFY currentIndexChanged)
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
    DestinationCandidateModel *candidates() { return &candidates_; }
    const QList<DestinationCandidate> &candidateRows() const { return candidates_.rows(); }
    int currentIndex() const;
    QString selectedTaskId() const { return selectedId_; }
    bool searching() const { return searching_; }
    bool fresh() const { return fresh_; }
    QString error() const { return error_; }

    // Resets the search and searches for an empty query. The core leaves the source task out
    // of the candidates.
    void begin(const QString &sourceTaskId);
    // Stops the search, drops answers that are still on their way and clears the query, the
    // candidates, the choice and the error.
    void reset();
    // Selects the previous or next candidate, stopping at the ends.
    Q_INVOKABLE void moveSelection(int step);
    Q_INVOKABLE void select(int index);

signals:
    void queryChanged();
    // The chosen task changed.
    void selectionChanged();
    // The chosen task's row changed, either with the choice or because the ranking moved it.
    void currentIndexChanged();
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
    DestinationCandidateModel candidates_;
    QString selectedId_;
    // Whether the user picked the selected task after the last change of the query.
    bool userChose_ = false;
    bool searching_ = false;
    bool fresh_ = false;
    QString error_;
    // A new search or a reset drops the answer to the previous one.
    LatestRequest<BridgeReply> search_;
};
