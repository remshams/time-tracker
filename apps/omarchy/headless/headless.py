"""What the E2E harness (e2e/) and the exploratory tools (explore/) share to run tt-desktop in a headless
sway session."""

from __future__ import annotations

import os
from pathlib import Path

APP_DIR = Path(__file__).resolve().parent.parent
REPO_DIR = APP_DIR.parent.parent
APP_BINARY = Path(os.environ.get("TT_DESKTOP_BINARY", APP_DIR / "build" / "tt-desktop"))
CLI_BINARY = Path(os.environ.get("TT_CLI_BINARY", REPO_DIR / "target" / "debug" / "tt-cli"))
SERVER_BINARY = Path(os.environ.get("TT_SERVER_BINARY", REPO_DIR / "target" / "debug" / "tt-server"))
# wtype uploads a new keymap on each run; the client needs a moment before the first key.
KEY_DELAY_MS = "250"

ATSPI_BUS = ["/usr/lib/at-spi-bus-launcher", "--launch-immediately"]
ATSPI_REGISTRY = ["/usr/lib/at-spi2-registryd"]
SWAY_ENV = {"WLR_BACKENDS": "headless", "WLR_LIBINPUT_NO_DEVICES": "1", "WLR_RENDERER": "pixman"}
# The app on sway's Wayland socket, with its accessibility tree on the bus without a screen reader.
APP_ENV = {"QT_QPA_PLATFORM": "wayland", "QT_LINUX_ACCESSIBILITY_ALWAYS_ON": "1"}


def sway_config(size: str = "1280x800") -> str:
    return f"output HEADLESS-1 resolution {size}\ndefault_border none\nxwayland disable\n"
