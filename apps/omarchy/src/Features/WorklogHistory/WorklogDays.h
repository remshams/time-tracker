#pragma once

#include <QDateTime>
#include <QList>
#include <QString>
#include <optional>

#include "Contracts/Models.h"
#include "Features/WorklogHistory/WorklogTimelineModel.h"

// The loaded worklogs grouped into local days by the Rust core (ADR 0049), with the labels
// and axis positions the timeline shows. The core owns the day rules: midnight splits,
// segment keys, day totals and the hour axis. This side only formats and places them.
struct WorklogDays {
    QList<TimelineDay> days;
    int axisStartHour = 9;
    int axisEndHour = 17;

    // Groups `worklogs` at `now` in the local time zone. `hasOlder` hides the oldest day's
    // total, which would be partial. Nothing when the core refuses the request, with its
    // message in `error`.
    static std::optional<WorklogDays> group(const QList<WorklogItem> &worklogs, const QDateTime &now, bool hasOlder,
                                            QString *error);
};
