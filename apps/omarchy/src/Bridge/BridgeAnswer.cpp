#include "Bridge/BridgeAnswer.h"

#include <QByteArray>

extern "C" {
#include "TrackerBridge.h"
}

BridgeReply takeBridgeAnswer(char *raw) {
    if (raw == nullptr) {
        return BridgeReply::failure(QStringLiteral("The tracker returned no answer"));
    }
    const QByteArray json(raw);
    tt_bridge_string_free(raw);
    return BridgeReply::fromEnvelope(json);
}
