"""What the E2E harness (e2e/) and the exploratory tools (explore/) share to run tt-desktop in a headless
sway session."""

from __future__ import annotations

import json
import os
import subprocess
import time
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


def wait_for_accessibility_bus(env: dict) -> None:
    """Returns once ATSPI_BUS answers, which the registry needs to find the accessibility bus."""
    subprocess.run(["gdbus", "wait", "--session", "--timeout", "10", "org.a11y.Bus"], check=True, env=env)


def sway_config(size: str = "1280x800") -> str:
    return f"output HEADLESS-1 resolution {size}\ndefault_border none\nxwayland disable\n"


# The virtual pointer that lets sway's seat click: built from pointer/ into the app's build folder.
POINTER_SOURCE = Path(__file__).resolve().parent / "pointer"
POINTER_BINARY = APP_DIR / "build" / "seat-pointer"


def build_pointer() -> None:
    """Compiles the virtual pointer helper when its sources are newer than the binary."""
    sources = list(POINTER_SOURCE.iterdir())
    if POINTER_BINARY.exists() and all(src.stat().st_mtime <= POINTER_BINARY.stat().st_mtime for src in sources):
        return
    POINTER_BINARY.parent.mkdir(parents=True, exist_ok=True)
    generated = POINTER_BINARY.parent / "seat-pointer-protocol"
    generated.mkdir(exist_ok=True)
    xml = POINTER_SOURCE / "wlr-virtual-pointer-unstable-v1.xml"
    header = generated / "wlr-virtual-pointer-unstable-v1-client-protocol.h"
    code = generated / "wlr-virtual-pointer-unstable-v1-protocol.c"
    subprocess.run(["wayland-scanner", "client-header", str(xml), str(header)], check=True)
    subprocess.run(["wayland-scanner", "private-code", str(xml), str(code)], check=True)
    subprocess.run(["cc", "-O2", f"-I{generated}", str(POINTER_SOURCE / "seat-pointer.c"), str(code),
                    "-lwayland-client", "-o", str(POINTER_BINARY)], check=True)


def window_origin(env: dict) -> tuple[int, int]:
    """Where sway placed the app's window, so window coordinates become seat coordinates."""
    tree = json.loads(subprocess.run(["swaymsg", "-t", "get_tree", "-r"], capture_output=True, text=True,
                                     env=env, check=True).stdout)

    def search(node):
        if node.get("pid") and node.get("visible"):
            return node["rect"]["x"], node["rect"]["y"]
        for child in node.get("nodes", []) + node.get("floating_nodes", []):
            hit = search(child)
            if hit:
                return hit
        return None

    return search(tree) or (0, 0)


def click_at(env: dict, x: int, y: int, button: str = "left", presses: int = 1) -> None:
    """Moves the seat's pointer to `x`,`y` and clicks `button` there `presses` times."""
    code = {"left": "button1", "right": "button3"}[button]
    cursor = ["swaymsg", "seat", "-", "cursor"]
    subprocess.run(cursor + ["set", str(x), str(y)], check=True, env=env, capture_output=True)
    for _ in range(presses):
        subprocess.run(cursor + ["press", code], check=True, env=env, capture_output=True)
        subprocess.run(cursor + ["release", code], check=True, env=env, capture_output=True)
        time.sleep(0.05)  # fixed-wait: the time between the clicks of a double click.
