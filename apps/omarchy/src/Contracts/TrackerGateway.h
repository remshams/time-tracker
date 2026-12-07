#pragma once

#include <QDateTime>
#include <QString>
#include <functional>

#include "Contracts/BridgeReply.h"
#include "Shared/LatestRequest.h"

// Where the tracker data lives: the local database or a tracker server.
struct ConnectionTarget {
    bool remote = false;
    QString serverUrl;

    bool operator==(const ConnectionTarget &other) const = default;
};

// The app's only way to the Rust core. Every call answers at most once, on the GUI thread;
// reads and reconnects still queued when the app quits never answer.
// Feature stores depend on this interface so that tests can script the replies.
// Reads take a ticket from a store's LatestRequest, so an answer that a newer read or a
// reset replaced never reaches the store. Writes and connecting answer every call.
class TrackerGateway {
public:
    using Callback = std::function<void(const BridgeReply &)>;
    using Ticket = LatestRequest<BridgeReply>::Ticket;

    virtual ~TrackerGateway() = default;

    // Opens the target and checks it. A failure keeps the previous connection.
    virtual void connectTo(const ConnectionTarget &target, Callback done) = 0;
    // Opens the target, checks it and closes it again, leaving the current connection alone.
    virtual void testConnection(const ConnectionTarget &target, Ticket done) = 0;

    // Refreshes resources and answers {tasks, tracking, report} for the given day.
    virtual void refreshOverview(const QDateTime &dayStart, const QDateTime &dayEnd, const QDateTime &now,
                                 Ticket done) = 0;
    virtual void history(const QString &taskId, const QString &cursor, Ticket done) = 0;

    virtual void createTask(const QString &name, const QDateTime &at, Callback done) = 0;
    virtual void renameTask(const QString &taskId, const QString &expectedName, const QString &name,
                            const QDateTime &at, Callback done) = 0;
    virtual void archiveTask(const QString &taskId, const QString &expectedName, const QDateTime &at,
                             Callback done) = 0;
    virtual void unarchiveTask(const QString &taskId, const QDateTime &at, Callback done) = 0;
    virtual void previewInactiveTasks(int inactiveDays, const QDateTime &asOf, Ticket done) = 0;
    virtual void archiveInactiveTasks(int inactiveDays, const QDateTime &asOf, Callback done) = 0;

    // An empty `expectedActiveWorklogId` expects the tracker to be idle.
    virtual void startTracking(const QString &taskId, const QString &expectedActiveWorklogId, const QDateTime &at,
                               Callback done) = 0;
    virtual void stopTracking(const QString &worklogId, const QDateTime &at, Callback done) = 0;

    // Empty end texts describe a running worklog.
    virtual void correctWorklog(const QString &worklogId, const QString &expectedStart, const QString &expectedEnd,
                                const QString &replacementStart, const QString &replacementEnd, const QDateTime &at,
                                Callback done) = 0;
    virtual void moveCandidates(const QString &sourceTaskId, const QString &query, Ticket done) = 0;
    virtual void moveWorklog(const QString &worklogId, const QString &expectedTaskId, const QString &expectedStart,
                             const QString &expectedEnd, const QString &destinationTaskId, Callback done) = 0;
    // Splits a worklog at `splitAt` into an earlier half, which keeps the id, and a later one.
    // An empty `movedHalf` keeps both on the task; "earlier" or "later" moves that half to
    // `destinationTaskId`. The answer is {earlier, later}.
    virtual void splitWorklog(const QString &worklogId, const QString &expectedTaskId, const QString &expectedStart,
                              const QString &expectedEnd, const QDateTime &splitAt, const QString &movedHalf,
                              const QString &destinationTaskId, const QDateTime &at, Callback done) = 0;
    virtual void deleteWorklog(const QString &worklogId, const QString &expectedTaskId, const QString &expectedStart,
                               const QString &expectedEnd, Callback done) = 0;
};
