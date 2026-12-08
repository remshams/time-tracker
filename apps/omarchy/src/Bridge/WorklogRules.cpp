#include "Bridge/WorklogRules.h"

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
    return QString::fromUtf8(QTimeZone::systemTimeZoneId());
}

BridgeReply days(const QJsonObject &request) {
    return call(tt_bridge_worklog_days, request);
}

BridgeReply previewCorrection(const QJsonObject &request) {
    return call(tt_bridge_preview_worklog_correction, request);
}

} // namespace WorklogRules
