#include "Contracts/BridgeReply.h"

#include <QDebug>
#include <QJsonDocument>
#include <QJsonObject>

BridgeReply BridgeReply::success(const QJsonValue &data) {
    BridgeReply reply;
    reply.ok = true;
    reply.data = data;
    return reply;
}

BridgeReply BridgeReply::failure(const QString &message, const QString &kind) {
    BridgeReply reply;
    reply.error = message;
    reply.kind = kind;
    return reply;
}

BridgeReply BridgeReply::fromEnvelope(const QByteArray &json) {
    QJsonParseError parseError;
    const QJsonDocument document = QJsonDocument::fromJson(json, &parseError);
    if (parseError.error != QJsonParseError::NoError || !document.isObject()) {
        return failure(QStringLiteral("The tracker returned an unreadable answer"));
    }
    const QJsonObject envelope = document.object();
    if (envelope.contains(QStringLiteral("data"))) {
        return success(envelope.value(QStringLiteral("data")));
    }
    BridgeReply reply = failure(envelope.value(QStringLiteral("error")).toString(QStringLiteral("Unknown error")),
                                envelope.value(QStringLiteral("kind")).toString(QStringLiteral("general")));
    reply.uncertain = envelope.value(QStringLiteral("uncertain")).toBool();
    // The message for the user leaves out the request URL and the cause.
    const QString detail = envelope.value(QStringLiteral("detail")).toString();
    if (!detail.isEmpty()) {
        qWarning().noquote() << detail;
    }
    return reply;
}

QString BridgeReply::userMessage(const QString &unconfirmed) const {
    return uncertain ? unconfirmed : error;
}
