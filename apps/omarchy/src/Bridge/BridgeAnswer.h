#pragma once

#include "Contracts/BridgeReply.h"

// Takes ownership of a string the bridge returned, frees it and decodes its envelope.
BridgeReply takeBridgeAnswer(char *raw);
