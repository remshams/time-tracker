#pragma once

#include <QDateTime>
#include <QObject>
#include <optional>

#include "Contracts/BridgeReply.h"
#include "Contracts/Models.h"

class DisplayClock;
class TrackerGateway;
class WorklogHistoryStore;

// The draft behind the "Edit times" dialog. It captures the worklog and its original
// timestamp texts when the dialog opens, shows them as local date and time fields, and
// sends the originals alongside the replacements so the core can reject a stale edit.
// The core owns the rules: it reads the fields, checks the times on every edit with the
// rules the write applies (ADR 0049), and rejects an overlap or a stale edit on save.
class WorklogCorrectionStore : public QObject {
    Q_OBJECT
    Q_PROPERTY(QString taskId READ taskId NOTIFY begun)
    Q_PROPERTY(bool running READ running NOTIFY begun)
    Q_PROPERTY(QString startDate READ startDate WRITE setStartDate NOTIFY fieldsChanged)
    Q_PROPERTY(QString startTime READ startTime WRITE setStartTime NOTIFY fieldsChanged)
    Q_PROPERTY(QString endDate READ endDate WRITE setEndDate NOTIFY fieldsChanged)
    Q_PROPERTY(QString endTime READ endTime WRITE setEndTime NOTIFY fieldsChanged)
    Q_PROPERTY(QString timeZone READ timeZone NOTIFY begun)
    // The draft's duration in seconds, or 0 while a field cannot be read.
    Q_PROPERTY(qint64 durationSeconds READ durationSeconds NOTIFY previewChanged)
    // Why the draft can't be saved, or empty when the core accepts its times.
    Q_PROPERTY(QString validationMessage READ validationMessage NOTIFY previewChanged)
    Q_PROPERTY(bool canSave READ canSave NOTIFY canSaveChanged)
    Q_PROPERTY(bool pending READ pending NOTIFY pendingChanged)
    Q_PROPERTY(QString error READ error NOTIFY errorChanged)
public:
    WorklogCorrectionStore(TrackerGateway *gateway, WorklogHistoryStore *history, DisplayClock *clock,
                           QObject *parent = nullptr);

    QString taskId() const { return original_ ? original_->taskId : QString(); }
    bool running() const { return original_ && original_->isRunning(); }
    QString startDate() const { return startDate_; }
    QString startTime() const { return startTime_; }
    QString endDate() const { return endDate_; }
    QString endTime() const { return endTime_; }
    void setStartDate(const QString &text);
    void setStartTime(const QString &text);
    void setEndDate(const QString &text);
    void setEndTime(const QString &text);
    QString timeZone() const { return timeZone_; }
    qint64 durationSeconds() const { return preview_.durationSeconds; }
    QString validationMessage() const { return preview_.message; }
    bool changed() const;
    bool canSave() const;
    bool pending() const { return pending_; }
    QString error() const { return error_; }

    // Captures the worklog from the shown history. False when it is not there any more.
    Q_INVOKABLE bool begin(const QString &worklogId);
    // Drops the draft. An answer to a save that is still open only triggers the refresh.
    Q_INVOKABLE void cancel();
    Q_INVOKABLE void save();

signals:
    // A new draft was captured.
    void begun();
    void fieldsChanged();
    void previewChanged();
    void canSaveChanged();
    void pendingChanged();
    void errorChanged();
    void saved();
    // A write finished, successfully or not; the history and the totals must reload.
    void refreshRequested();

private:
    // The core's check of the draft: the timestamps a save sends, or why it can't.
    struct Preview {
        QString startText;
        QString endText; // Empty for a running worklog.
        qint64 durationSeconds = 0;
        QString message;
    };

    bool startChanged() const;
    bool endChanged() const;
    // Asks the core to check the fields and announces the result.
    void refreshPreview();
    void fieldEdited(QString &field, const QString &text);
    void refreshState();
    void refreshCanSave();
    void setPending(bool pending);
    void setError(const QString &error);
    void finish(const BridgeReply &reply);

    TrackerGateway *gateway_;
    WorklogHistoryStore *history_;
    DisplayClock *clock_;
    std::optional<WorklogItem> original_;
    QString initialStartDate_;
    QString initialStartTime_;
    QString initialEndDate_;
    QString initialEndTime_;
    QString startDate_;
    QString startTime_;
    QString endDate_;
    QString endTime_;
    QString timeZone_;
    Preview preview_;
    bool pending_ = false;
    bool canSave_ = false;
    QString error_;
    // Each draft and each save takes a new session; answers for an older one are dropped.
    int session_ = 0;
    // Whether a draft is open. The preview of a running worklog only ticks while it is.
    bool active_ = false;
};
