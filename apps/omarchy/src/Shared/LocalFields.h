#pragma once

#include <QDateTime>
#include <QString>
#include <optional>

// Local dates and times as the text fields of the dialogs show and read them.
namespace LocalFields {
// "2026-11-20" in local time.
QString date(const QDateTime &value);
// "09:30" in local time. Seconds are not part of the editors.
QString time(const QDateTime &value);
// "CET (UTC+0100)", the zone the fields of `value` are in.
QString zone(const QDateTime &value);
// The local instant the two fields name, or nothing while one cannot be read. Dates need
// four-digit years and two-digit months and days; hours may have one digit.
std::optional<QDateTime> parse(const QString &dateText, const QString &timeText);
} // namespace LocalFields
