#include "Features/DailyNotes/DailyNoteCopy.h"

#include "Features/DailyNotes/DailyNoteText.h"

#include <QStringList>

namespace DailyNoteCopy {

namespace {

constexpr qint64 quarterHour = qint64{15} * 60;

QString cell(QString text) {
    return text.replace(QLatin1Char('\t'), QLatin1Char(' '));
}

// A spreadsheet reads a quoted cell as one cell, line breaks included, and a doubled quote inside
// it as one quote.
QString noteCell(const QString &note) {
    QString text = cell(note);
    if (!text.contains(QLatin1Char('\n')) && !text.contains(QLatin1Char('"'))) {
        return text;
    }
    text.replace(QLatin1Char('"'), QStringLiteral("\"\""));
    return QLatin1Char('"') + text + QLatin1Char('"');
}

} // namespace

qint64 roundedSeconds(qint64 seconds) {
    const qint64 value = qMax<qint64>(0, seconds);
    return (value + quarterHour / 2) / quarterHour * quarterHour;
}

QString roundedDuration(qint64 seconds) {
    const qint64 minutes = roundedSeconds(seconds) / 60;
    if (minutes < 60) {
        return QStringLiteral("%1m").arg(minutes);
    }
    return QStringLiteral("%1h %2m").arg(minutes / 60).arg(minutes % 60);
}

QString row(const Row &row) {
    return cell(row.taskName) + QLatin1Char('\t') + roundedDuration(row.seconds) + QLatin1Char('\t') +
           noteCell(DailyNoteText::normalized(row.note));
}

QString rows(const QList<Row> &rows) {
    QStringList lines;
    for (const Row &each : rows) {
        lines.append(row(each));
    }
    return lines.join(QLatin1Char('\n'));
}

} // namespace DailyNoteCopy
