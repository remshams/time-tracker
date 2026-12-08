#include "Bridge/WorklogRules.h"

#include <QDateTime>
#include <QJsonDocument>
#include <QTimeZone>

#include "Bridge/BridgeAnswer.h"

extern "C" {
#include "TrackerBridge.h"
}

namespace {

BridgeReply call(char *(*rule)(const char *), const QJsonObject &request) {
    const QByteArray json = QJsonDocument(request).toJson(QJsonDocument::Compact);
    return takeBridgeAnswer(rule(json.constData()));
}

} // namespace

namespace WorklogRules {

QString localTimeZone() {
    // Qt reads TZ again on each call, so this follows a zone that changed while the app runs.
    // Qt also takes POSIX rules such as "CET-1" as IDs, so only its list of names tells IANA zones apart.
    static const QList<QByteArray> ianaIds = QTimeZone::availableTimeZoneIds();
    const QByteArray id = QTimeZone::systemTimeZoneId();
    if (ianaIds.contains(id)) {
        return QString::fromUtf8(id);
    }
    // A POSIX TZ rule, or a system without zone settings such as a bare container, has no
    // IANA name. A fixed zone with the current offset keeps today's clock times right, but
    // not across a daylight saving change. Etc/GMT names count west of UTC as positive.
    const int offset = QDateTime::currentDateTime().offsetFromUtc();
    if (offset == 0 || offset % 3600 != 0) {
        return QStringLiteral("UTC");
    }
    const int hours = -offset / 3600;
    return QStringLiteral("Etc/GMT%1%2").arg(hours > 0 ? QStringLiteral("+") : QString()).arg(hours);
}

BridgeReply days(const QJsonObject &request) {
    return call(tt_bridge_worklog_days, request);
}

BridgeReply previewCorrection(const QJsonObject &request) {
    return call(tt_bridge_preview_worklog_correction, request);
}

} // namespace WorklogRules
