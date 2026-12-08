#include "Features/WorklogHistory/WorklogDays.h"

#include <QCoreApplication>
#include <QJsonArray>
#include <QJsonObject>
#include <QSet>

#include "Bridge/WorklogRules.h"
#include "Shared/Format.h"

namespace {

QJsonObject request(const QList<WorklogItem> &worklogs, const QDateTime &now, bool hasOlder) {
    QJsonArray rows;
    for (const WorklogItem &worklog : worklogs) {
        rows.append(QJsonObject{
            {QStringLiteral("id"), worklog.id},
            {QStringLiteral("start"), worklog.startText},
            {QStringLiteral("end"), worklog.isRunning() ? QJsonValue(QJsonValue::Null) : QJsonValue(worklog.endText)},
        });
    }
    return {
        {QStringLiteral("worklogs"), rows},
        {QStringLiteral("timeZone"), WorklogRules::localTimeZone()},
        {QStringLiteral("now"), Timestamps::format(now)},
        {QStringLiteral("hasOlder"), hasOlder},
    };
}

// Where an hour of the day sits on the axis, from 0 to 1.
double axisPosition(double hour, int startHour, int endHour) {
    return qBound(0.0, (hour - startHour) / (endHour - startHour), 1.0);
}

QDateTime instant(const QJsonObject &json, const QString &key) {
    return Timestamps::parse(json.value(key).toString()).value_or(QDateTime());
}

TimelineEntry entry(const QJsonObject &segment, const QSet<QString> &runningIds, int startHour, int endHour) {
    const QString worklogId = segment.value(QStringLiteral("worklogId")).toString();
    const bool running = segment.value(QStringLiteral("running")).toBool();
    const double endHourOfDay = segment.value(QStringLiteral("endHour")).toDouble();
    const QString endLabel = running                ? QCoreApplication::translate("WorklogDays", "now")
                             : endHourOfDay >= 24.0 ? QStringLiteral("24:00")
                                                    : Format::clockTime(instant(segment, QStringLiteral("end")));
    return TimelineEntry{
        .worklogId = worklogId,
        .rowKey = segment.value(QStringLiteral("key")).toString(),
        .running = running,
        .worklogRunning = runningIds.contains(worklogId),
        .startLabel = Format::clockTime(instant(segment, QStringLiteral("start"))),
        .endLabel = endLabel,
        .seconds = segment.value(QStringLiteral("seconds")).toInteger(),
        .runningOffset = segment.value(QStringLiteral("offsetSeconds")).toInteger(),
        .from = axisPosition(segment.value(QStringLiteral("startHour")).toDouble(), startHour, endHour),
        .to = axisPosition(endHourOfDay, startHour, endHour),
    };
}

TimelineDay day(const QJsonObject &json, const QSet<QString> &runningIds, int startHour, int endHour) {
    TimelineDay result;
    result.date = QDate::fromString(json.value(QStringLiteral("date")).toString(), Qt::ISODate);
    // The core decides which local date is today; the label only names it.
    const QDate today = result.date.addDays(json.value(QStringLiteral("daysAgo")).toInteger());
    result.label = Format::dayLabel(result.date, today);
    const QJsonValue total = json.value(QStringLiteral("totalSeconds"));
    if (total.isDouble()) {
        result.totalSeconds = total.toInteger();
    }
    for (const auto &segment : json.value(QStringLiteral("segments")).toArray()) {
        const TimelineEntry part = entry(segment.toObject(), runningIds, startHour, endHour);
        if (part.running) {
            result.runningWorklogId = part.worklogId;
            result.runningSeconds = part.seconds;
            result.runningOffset = part.runningOffset;
        }
        result.entries.append(part);
    }
    return result;
}

} // namespace

std::optional<WorklogDays> WorklogDays::group(const QList<WorklogItem> &worklogs, const QDateTime &now, bool hasOlder,
                                              QString *error) {
    const BridgeReply reply = WorklogRules::days(request(worklogs, now, hasOlder));
    if (!reply.ok) {
        *error = reply.error;
        return std::nullopt;
    }
    const QJsonObject data = reply.data.toObject();
    const QJsonObject axis = data.value(QStringLiteral("axis")).toObject();
    WorklogDays result;
    result.axisStartHour = axis.value(QStringLiteral("startHour")).toInt();
    result.axisEndHour = axis.value(QStringLiteral("endHour")).toInt();
    QSet<QString> runningIds;
    for (const WorklogItem &worklog : worklogs) {
        if (worklog.isRunning()) {
            runningIds.insert(worklog.id);
        }
    }
    for (const auto &json : data.value(QStringLiteral("days")).toArray()) {
        result.days.append(day(json.toObject(), runningIds, result.axisStartHour, result.axisEndHour));
    }
    return result;
}
