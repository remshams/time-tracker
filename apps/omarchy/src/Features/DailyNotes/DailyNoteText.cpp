#include "Features/DailyNotes/DailyNoteText.h"

#include <QList>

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
