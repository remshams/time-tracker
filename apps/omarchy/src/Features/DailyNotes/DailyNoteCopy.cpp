#include "Features/DailyNotes/DailyNoteCopy.h"

#include <QStringList>

namespace DailyNoteCopy {

namespace {

constexpr qint64 quarterHour = qint64{15} * 60;

QString cell(QString text) {
    return text.replace(QLatin1Char('\t'), QLatin1Char(' '));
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
    QString note = DailyNoteText::normalized(row.note);
    note.replace(QLatin1Char('\n'), QStringLiteral("; "));
    return cell(row.taskName) + QLatin1Char('\t') + roundedDuration(row.seconds) + QLatin1Char('\t') + cell(note);
}

QString rows(const QList<Row> &rows) {
    QStringList lines;
    for (const Row &each : rows) {
        lines.append(row(each));
    }
    return lines.join(QLatin1Char('\n'));
}

} // namespace DailyNoteCopy

namespace DailyNoteText {

QString normalized(const QString &text) {
    QString result = text;
    result.replace(QStringLiteral("\r\n"), QStringLiteral("\n"));
    result.replace(QLatin1Char('\r'), QLatin1Char('\n'));
    // QML's TextArea hands over paragraph separators for line breaks typed into it.
    result.replace(QChar::ParagraphSeparator, QLatin1Char('\n'));
    result.replace(QChar::LineSeparator, QLatin1Char('\n'));
    return result.trimmed();
}

int length(const QString &text) {
    return static_cast<int>(text.toUcs4().size());
}

} // namespace DailyNoteText
