#pragma once

#include <QJsonObject>
#include <QString>

#include "Contracts/BridgeReply.h"

// The worklog rules of the Rust core that need no open bridge (ADR 0049). The calls are
// synchronous and cheap, so stores call them on the GUI thread whenever their input changes.
// Tests run the real rules, so a change to a rule in Rust shows in the Qt tests.
namespace WorklogRules {
// The IANA name of the local time zone, such as "Europe/Berlin", which the requests take.
// Without one, a fixed zone with the current offset, such as "Etc/GMT-1", or "UTC" when the
// offset isn't whole hours.
QString localTimeZone();
// tt_bridge_worklog_days: the worklogs grouped into local days with one hour axis.
BridgeReply days(const QJsonObject &request);
// tt_bridge_preview_worklog_correction: the checked times and duration of a correction draft.
BridgeReply previewCorrection(const QJsonObject &request);
} // namespace WorklogRules
