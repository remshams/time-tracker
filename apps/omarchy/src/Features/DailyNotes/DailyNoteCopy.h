#pragma once

#include <QList>
#include <QString>

// The text Today's notes puts on the clipboard for a spreadsheet. The macOS app copies the
// same format, and both test it against the same cases (ADR 0047).
namespace DailyNoteCopy {

struct Row {
    QString taskName;
    qint64 seconds = 0;
    QString note;
};

// `seconds` rounded to the nearest 15 minutes, halves away from zero: "1h 30m", or "45m" and
// "0m" below an hour. Negative input counts as zero.
QString roundedDuration(qint64 seconds);
// The seconds roundedDuration() shows.
qint64 roundedSeconds(qint64 seconds);
// "name \t rounded duration \t note". Tabs become spaces. A note with a line break or a double
// quote is wrapped in double quotes, with each quote inside doubled, so each task stays one
// spreadsheet row with three cells and the note keeps its line breaks.
QString row(const Row &row);
// The rows joined with line breaks, without a trailing one.
QString rows(const QList<Row> &rows);

} // namespace DailyNoteCopy
