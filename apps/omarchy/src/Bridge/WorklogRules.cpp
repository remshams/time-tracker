#include "Bridge/WorklogRules.h"

#include <QDateTime>
#include <QJsonDocument>
#include <QTimeZone>
#include <algorithm>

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
    // IANA name. A zone with the current offset keeps today's clock times right, but not
    // across a daylight saving change.
    const QDateTime now = QDateTime::currentDateTime();
    const int offset = now.offsetFromUtc();
    if (offset == 0) {
        return QStringLiteral("UTC");
    }
    if (offset % 3600 == 0) {
        // Etc/GMT names count west of UTC as positive.
        const int hours = -offset / 3600;
        return QStringLiteral("Etc/GMT%1%2").arg(hours > 0 ? QStringLiteral("+") : QString()).arg(hours);
    }
    // No Etc/GMT name has a fractional offset, so take the first named zone with this standard
    // offset and no coming change, such as Asia/Colombo for +05:30. A zone with daylight
    // saving would read times after its next change wrongly, so it doesn't count. Qt also
    // lists offset IDs such as "UTC+05:30", which aren't IANA names.
    QList<QByteArray> candidates = QTimeZone::availableTimeZoneIds(offset);
    std::sort(candidates.begin(), candidates.end());
    for (const QByteArray &candidate : candidates) {
        const QTimeZone zone(candidate);
        if (!candidate.startsWith("UTC") && !zone.nextTransition(now).atUtc.isValid()) {
            return QString::fromUtf8(candidate);
        }
    }
    // Without a match the rules reject the system's own ID, and the history and the correction
    // dialog show that error instead of reading local times in the wrong zone.
    return QString::fromUtf8(id);
}

BridgeReply days(const QJsonObject &request) {
    return call(tt_bridge_worklog_days, request);
}

BridgeReply previewCorrection(const QJsonObject &request) {
    return call(tt_bridge_preview_worklog_correction, request);
}

} // namespace WorklogRules
