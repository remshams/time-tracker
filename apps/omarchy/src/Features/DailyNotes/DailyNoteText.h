#pragma once

#include <QString>

// The rules of a note's text that the core checks too, so the counter matches the core. The core
// trims a note, stores "\n" line endings and accepts at most 2000 Unicode scalar values
// (docs/architecture/adr/0047-keep-a-daily-note-per-task-and-local-date.md).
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
