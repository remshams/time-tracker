#pragma once

#include <QDate>
#include <QStringList>
#include <optional>

#include "Shared/KeyedListModel.h"

// The part of one worklog that falls on one local day, placed on the day's hour axis.
struct TimelineEntry {
    QString worklogId;
    // A worklog past midnight has one entry per day; the key tells them apart.
    QString rowKey;
    // The part runs now: the running worklog's part on the day it ends.
    bool running = false;
    // Every part of a running worklog, also yesterday's, belongs to a worklog that can't be deleted.
    bool worklogRunning = false;
    QString startLabel;
    QString endLabel;
    qint64 seconds = 0;
    // Seconds between the worklog's start and this part's start, so the running part's
    // length is the tracking timer minus this offset.
    qint64 runningOffset = 0;
    // Where the part starts and ends on the axis, from 0 to 1.
    double from = 0;
    double to = 0;
};

// One local day of the timeline with its worklog parts, newest first.
struct TimelineDay {
    QDate date;
    QString label;
    // Hidden on the oldest day while older worklogs are not loaded, because it would be partial.
    std::optional<qint64> totalSeconds;
    // The running part of the day, which QML keeps current between updates.
    QString runningWorklogId;
    qint64 runningSeconds = 0;
    qint64 runningOffset = 0;
    QList<TimelineEntry> entries;
};

// One row of the timeline list: a day header or one of its entries.
struct TimelineRow {
    TimelineDay day; // A header's day, without its entries. Entry rows leave it empty.
    std::optional<TimelineEntry> entry;

    QString key() const { return entry ? entry->rowKey : day.date.toString(Qt::ISODate); }
};

// The timeline as one flat list: each day's header row followed by its entry rows. A flat
// list keeps every row's delegate with one keyed update; a model per day would need a second
// diff for the entries of each day. The minute update of a running worklog changes the roles
// of its own row and its day's header, so the other rows keep their open menus.
class WorklogTimelineModel : public KeyedListModel<TimelineRow> {
    Q_OBJECT
    // The entry keys in display order, for keyboard navigation.
    Q_PROPERTY(QStringList entryKeys READ entryKeys NOTIFY entryKeysChanged)
public:
    enum Role {
        KindRole = Qt::UserRole + 1,
        RowKeyRole,
        LabelRole,
        TotalSecondsRole,
        RunningWorklogIdRole,
        RunningSecondsRole,
        RunningOffsetRole,
        WorklogIdRole,
        RunningRole,
        WorklogRunningRole,
        StartLabelRole,
        EndLabelRole,
        SecondsRole,
        FromRole,
        ToRole,
    };

    using KeyedListModel::KeyedListModel;

    QHash<int, QByteArray> roleNames() const override;
    QStringList entryKeys() const { return entryKeys_; }
    // The list index of the row with `key`, or -1, so the view can scroll to the selected row.
    Q_INVOKABLE int indexOf(const QString &key) const { return indexOfKey(key); }

    void setDays(const QList<TimelineDay> &days);

signals:
    void entryKeysChanged();

protected:
    QVariant value(const TimelineRow &row, int role) const override;

private:
    QStringList entryKeys_;
};
