#include "Shared/LocalFields.h"

#include <QCoreApplication>
#include <QRegularExpression>
#include <QTimeZone>

namespace LocalFields {

QString date(const QDateTime &value) {
    return value.toLocalTime().toString(QStringLiteral("yyyy-MM-dd"));
}

QString time(const QDateTime &value) {
    return value.toLocalTime().toString(QStringLiteral("HH:mm"));
}

QString zone(const QDateTime &value) {
    const QDateTime local = value.toLocalTime();
    return QCoreApplication::translate("LocalFields", "%1 (UTC%2)")
        .arg(local.toString(QStringLiteral("t")), local.toString(QStringLiteral("tt")));
}

std::optional<QDateTime> parse(const QString &dateText, const QString &timeText) {
    static const QRegularExpression datePattern(QStringLiteral("^(\\d{4})-(\\d{2})-(\\d{2})$"));
    static const QRegularExpression timePattern(QStringLiteral("^(\\d{1,2}):(\\d{2})$"));
    const QRegularExpressionMatch dateMatch = datePattern.match(dateText);
    const QRegularExpressionMatch timeMatch = timePattern.match(timeText);
    if (!dateMatch.hasMatch() || !timeMatch.hasMatch()) {
        return std::nullopt;
    }
    const QDate day(dateMatch.captured(1).toInt(), dateMatch.captured(2).toInt(), dateMatch.captured(3).toInt());
    const QTime clock(timeMatch.captured(1).toInt(), timeMatch.captured(2).toInt());
    if (!day.isValid() || !clock.isValid()) {
        return std::nullopt;
    }
    // Qt moves a time that a daylight-saving gap skips, such as 02:30 when the clocks jump from 02:00 to 03:00, to a
    // valid instant with another clock time. Such a time names no instant, so it can't be read.
    const QDateTime value(day, clock, QTimeZone::LocalTime);
    if (!value.isValid() || value.date() != day || value.time() != clock) {
        return std::nullopt;
    }
    return value;
}

} // namespace LocalFields
