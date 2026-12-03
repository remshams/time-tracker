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
// "name \t rounded duration \t note". Tabs become spaces and the note's line breaks become "; ",
// so each task stays one spreadsheet row with three cells.
QString row(const Row &row);
// The rows joined with line breaks, without a trailing one.
QString rows(const QList<Row> &rows);

} // namespace DailyNoteCopy

// The rules of a note's text that the core checks too, so the counter matches the core.
namespace DailyNoteText {

// The most Unicode scalar values a note may have.
constexpr int maximumLength = 2000;
// The counter appears from this length on.
constexpr int counterThreshold = 1900;

// Trimmed, with "\n" line endings.
QString normalized(const QString &text);
// Unicode scalar values, not UTF-16 units: an emoji counts once.
int length(const QString &text);

} // namespace DailyNoteText
